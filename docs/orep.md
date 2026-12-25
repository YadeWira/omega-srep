# OREP: dedup de largo alcance en streaming (reemplazo de REP)

**Estado: 0.0.12, pre-release (2026-12-02).** Formato `spec/orep-format.md`,
versión 4, **congelado el 2026-11-21**: no cambia más, y todo decoder
posterior lee los streams de la versión 4 sin flags. Los fija
`tests/fixtures/orep4/`.

OREP es un preprocesador de una pasada, en streaming, que va delante de un
compresor (lzma, zstd...). Saca las repeticiones largas dentro de una
ventana de hasta ~3,75 GB y deja el resto como literales. Se escribió para
**PArc**, que necesita reemplazar REP de FreeArc (GPL) por algo MIT. Es
clean-room: no se leyó `rep.cpp` ni `srep.cpp`, y el formato es propio. Vive
en este repo junto a OSREP, con releases aparte (`orep-vX.Y.Z`).

## Diseño

- **Ring en slots (0.0.4).** El ring es un arreglo de slots de un chunk
  (potencia de 2), cada uno reservado cuando se usa por primera vez: no hay
  realloc, y la memoria es la que se usa (ver `docs/orep-audit-2026-11-18.md`).
- **Ring de la ventana.** La entrada entra a un ring de
  `ceil(W/C)*C + C` bytes por slots de C bytes (default 4 MiB). Cada slot
  lleno, o un flush, o el final, se busca y sale como un bloque.
- **Anclas por contenido.** Un gear hash (`h = 2h + T[byte]`) marca anclas
  donde unos bits del hash, todos dentro de los últimos `gram` bytes, son
  cero: más o menos una cada `s` posiciones, más una forzada si pasan `4s`
  sin ninguna (para corridas y períodos cortos). `gram = min(32, L/2)` y `s`
  es la potencia de 2 más grande que entra en `(L - gram + 1) / densidad`.
- **Período en las anclas forzadas (0.0.9).** Una forzada cae por
  posición, no por contenido: en una corrida o un período corto la tabla
  solo le ofrece un múltiplo de `4s`, o nada, y las repeticiones de 256–384
  bytes se perdían. Ahora prueba primero el período de su gram (el menor
  `p` de 1 a 16 con el gram igual `p` bytes antes), que gana si empata.
- **Candidatos (0.0.3).** El bucket guarda hasta cuatro copias del mismo
  gram; la verificación compara hasta 256 bytes hacia adelante con cada una
  y se queda con la que más coincide (`-c1`: una entrada por gram, como en
  0.0.2).
- **Alineación por bloque (0.0.3).** Con `-a0` (default) cada bloque se
  alinea a 1 si ~4096 bytes repartidos en él son en un 90 % texto ASCII, y
  a 4 si no; el valor va en la cabecera del bloque.
- **Tabla.** Buckets de 4 entradas (32 bytes, una línea de caché) con tag de
  32 bits y posición, uno por cada 4 anclas esperadas en la ventana
  (redondeado a 64; desde 0.0.9 no a una potencia de 2: el bucket sale de
  una multiplicación); como mucho una entrada por gram (la copia nueva
  reemplaza la vieja), la más nueva primero. Se hace prefetch del bucket 16
  anclas antes y de los bytes del candidato 6 anclas antes.
- **Match.** Un candidato se verifica y se extiende hacia adelante y hacia
  atrás. El largo se recorta a un múltiplo de `-a`. Con `-r<n>` (0.0.9,
  `P.RunKeep`, 0 por defecto) un match que solo cubre una corrida de un
  byte y mide menos de `n` se deja como literales: tor o lz4 la codifican
  casi gratis, y el match cuesta más. Con lzma detrás no conviene. Un match que llega al
  final del bloque sigue en el bloque siguiente con la misma distancia.
- **Bloque.** Primero las tres columnas (literales antes, largo, distancia,
  en varints), después un relleno de ceros para que cada literal quede en su
  posición de entrada módulo `-a`, los literales y el CRC-32C del bloque.
- **Decodificador.** Solo necesita el ring. Cada bloque se valida antes de
  copiar nada (largos, distancias contra la ventana y contra el inicio del
  stream, tamaño de columnas, relleno) y se emite recién después de comprobar
  el CRC. Con datos dañados nunca lee ni escribe fuera del ring. `-M` o el
  `MemLimit` de la API rechazan un stream que pida más memoria.
- **Determinismo.** Los mismos parámetros dan los mismos bytes en todas las
  plataformas. El núcleo en C (`src/c/orep_core.c`) y la referencia en Pascal
  (`-dOREP_NO_NATIVE`) dan el mismo stream, y lo verifica `tests/orep.sh`.

## API (`src/orep/orep.pas`)

Estilo zlib, sin callbacks y sin estado global: un estado por hilo.

```pascal
var P: TOrepParams; E: TOrepEnc; D: TOrepDec;

OrepParamsDefault(P);        { W 512 MiB, -l64, -a4, bloque 4 MiB }
P.Window := 96 shl 20;
P.SizeHint := TamanoTotal;   { opcional: ventana más chica si entra }
OrepEncInit(E, P);
R := OrepEncRun(E, NextIn, AvailIn, NextOut, AvailOut,
                OREP_RUN | OREP_FLUSH | OREP_FINISH);
OrepEncEnd(E);

OrepDecInit(D, MemLimit);    { 0 = sin límite }
R := OrepDecRun(D, NextIn, AvailIn, NextOut, AvailOut);
OrepDecEnd(D);
```

Desde 0.0.7, sin copiar la salida y reusando la memoria entre streams:

```pascal
R := OrepDecPeek(D, NextIn, AvailIn, Data, Count);  { Data: bytes ya
                                  verificados, en la memoria del decoder }
... usar Data[0..Count) ...
OrepDecSkip(D, Count);           { o menos: los que se usaron }
OrepDecReset(D);                 { otro stream; si tiene el mismo chunk y
                                   un ring igual, no reserva de nuevo }
```

`Peek` ahorra la copia ring → buffer del que llama, y `Reset` los fallos de
página de llenar un ring nuevo (en memoria, tilin_512m `-l256 -c1`: 260–285
ms con `Run`, 190–205 con `Peek`, 145–165 con `Peek` + `Reset`).
`OrepEncReset` ya existía para el encoder.

`Run` devuelve `OREP_OK` (llamar de nuevo con más entrada o más lugar),
`OREP_END` (stream completo y todo escrito) o un error negativo.
`OrepEncodeBuf`/`OrepDecodeBuf` hacen un buffer entero. `OrepEncMemory(P)`
y `OrepDecMemory(W, C)` dan el máximo que va a reservar cada lado, para un
limitador de memoria.

Para enlazar: `orep.pas` más `orep_core.o` del target (el paquete
`orep-unit-<ver>.tar.gz` del release los trae para Linux x86_64/x86/arm64 y
Windows x64/x86). El objeto no usa la libc.

## Memoria

| ventana | -l | encoder | decoder |
|---:|---:|---:|---:|
| 96 MiB | 64 | ~270 MB | ~135 MB |
| 96 MiB | 512 | ~150 MB | ~135 MB |
| 512 MiB | 512 | ~590 MB | ~530 MB |

El encoder es ring + tabla (`32 * NBuck`, con `NBuck` ≈ `W / (4s)`
redondeado a 64; hasta 0.0.8, a la potencia de 2 de arriba); el decoder,
ring más las columnas de un bloque.

## Formato 4 congelado (2026-11-21)

Wira congeló el formato 4 después de que PArc integró 0.0.10 (los archivos
de OREP en PArc son idénticos a los del release) y lo midió contra REP en
su matriz completa. Antes se hizo una prueba cruzada con el build de PArc:
42 archivos `.parc` con solo el método `orep` (3 entradas: 10 KB, 10 MB y
128 MB de TILIN; 7 juegos de parámetros, entre ellos los presets `-m1`…`-mxx`
y `l32:s8:b64kb:d1mb`; 1 y 4 hilos). De cada uno se sacó el stream OREP:
- los 42 se decodifican bien con el build nativo, con la referencia y con
  el oráculo de `tests/orep_spec.py` (que solo sigue la especificación);
- los 42 son idénticos byte a byte a los del CLI con las mismas opciones (6
  solo cuando la entrada llega por stdin: el CLI recorta la ventana al
  tamaño del archivo y PArc no), así que PArc también lee los del CLI.

`tests/fixtures/orep4/` guarda 11 streams de 0.0.10 (vacío, runs y copias
solapadas, varios chunks, ventana del tamaño del chunk, alineación 1 y 4,
`-r`, y uno hecho a mano con todos los varints más largos de lo necesario).
`tests/orep.sh` los decodifica con los dos builds y con el oráculo; su
sha256 no puede cambiar.

## 0.0.15: más rápido que REP con 4 hilos (2026-12-25)

Mismo formato 4: 0.0.14 lee estos streams. Los bytes de la salida cambian
con `-l512` o más y con `-l16`…`-l32` (densidad y tabla, abajo).

- **Sonda en dos franjas.** Con 3 hilos o más, la tabla se reparte en dos
  mitades por número de bucket y dos hilos la recorren a la vez, cada uno
  en orden de segmento dentro de la suya: la tabla termina igual que con un
  hilo. `orep_split` reparte las anclas, `orep_probes` recorre una franja y
  `orep_merge` junta los candidatos. Con 2 hilos, una sola (dos franjas
  eran más lentas).
- **CRC del bloque** en un hilo de la búsqueda, no en el del que llama.
- **Sin copias en el CLI.** `OrepEncRoom` / `OrepEncFilled` leen la entrada
  directo en el ring, y con `P.DirectOut` > 0 `OrepEncPeek` / `OrepEncSkip`
  dan los tramos largos de literales sin copiarlos.
- **Tabla pedida al sistema** (`mmap` / `VirtualAlloc`), que ya viene en
  cero. Se toca una vez por página grande antes de la primera búsqueda: si
  lo primero es una lectura, Linux da páginas de 4 KiB y la sonda es ~10 %
  más lenta.
- **Densidad automática** (`Density` = 0, por defecto): 8 con `-l512` o más
  y 4 si no. Con 4, `-l512` perdía coincidencias apenas más largas que el
  mínimo (redis: +0,24 % contra REP con lzma máximo; ahora +0,05 %).
- **Tabla de 3/4** cuando hay un ancla cada 4 bytes o menos (`-l32`): de
  314 a 265 MB con `-w96m` (REP: 277), hasta 0,1 % más grande con lzma.
- **`-t` por defecto 4** (o las CPU que haya, si son menos).

Descartado: dejarle al compresor de atrás los matches cortos que alcanza
solo (como `--for` de OSREP). Con lzma rápido webkit mejoraba 0,3 %, pero
los otros siete conjuntos medidos perdían, hasta un 7 % (redis), contra `-l32` normal.

Pared, mejor de 5, `-w96m`, Xeon con carga ~12 (segundos):

| | REP | 0.0.14 `-t4` | 0.0.15 (`-t4`) |
|---|---:|---:|---:|
| webkit `-l512` / `-l64` / `-l32` | 0,33 / 1,06 / 1,73 | 0,32 / 0,65 / 1,41 | 0,31 / 0,50 / 1,17 |
| silesia `-l512` / `-l64` / `-l32` | 0,37 / 1,08 / 1,63 | 0,37 / 0,83 / 1,49 | 0,35 / 0,75 / 1,24 |
| zpaqstd (7 versiones) `-l512` / `-l64` / `-l32` | 0,41 / 0,64 / 0,89 | 0,28 / 1,17 / 2,05 | 0,24 / 0,67 / 1,13 |

REP sigue siendo más rápido en zpaqstd con `-l32` (casi todo es repetido y
OREP mira también las anclas de dentro de los matches; su salida es 16 %
más chica). Decodificar cuesta lo mismo que en 0.0.14.

Tamaño final, el mejor `-l` de cada uno, 21 conjuntos: con lzma de `-m4`,
OREP −0,34 % en total y a lo sumo +0,08 % (webkit); con lzma máximo,
−0,23 % y a lo sumo +0,07 %.

Fallos arreglados (los encontró una revisión independiente):

- El CLI tomaba un **error de lectura** de la entrada como su fin: dejaba un
  stream válido con la entrada a medias y salía con 0. Ahora es un error.
- En 32 bits, una tabla de 4 GiB o más (`-l16 -w1400m`) se reservaba mucho
  más chica y fallaba con una violación de acceso; ahora es falta de memoria.
- Faltaba una barrera al terminar los workers: en ARM64, `OrepEncEnd` podía,
  en teoría, no volver. No se vio nunca en una máquina real.
- `OrepEncMemory` se quedaba corta por unos KB.

## 0.0.13: un CLI más seguro, `-i`, `--verify`, `-v2`, 2 hilos (2026-12-11)

Solo cambia el CLI; el formato 4, la unidad y el núcleo C son los mismos,
y los streams salen iguales byte a byte.

- **La salida se borra si algo falla**: un stream dañado o truncado, un
  error de escritura, y también Ctrl+C, SIGTERM y SIGHUP (Windows: Ctrl+C,
  Ctrl+Break, cerrar la consola). Antes quedaba un archivo a medias.
- **Salida = entrada**: rechazada con código 2 antes de abrir nada (`./`,
  enlaces simbólicos y duros; en Windows, por índice de archivo). Antes en
  Linux fallaba por casualidad, con un mensaje confuso y código 1.
- **Un stream OREP como entrada** de una codificación es un error (2) sin
  `--recompress`, también en stdin.
- Un stdin, stdout o stderr cerrado se reabre en `/dev/null` primero.
- **`-i`** muestra la cabecera (bloque, ventana, alineación, match mínimo,
  la memoria para decodificar); **`--verify`** decodifica sin escribir.
- **`-v2`** muestra el progreso cada medio segundo; `-v`/`-v1` es la línea
  final de siempre y `-v0` es `-q`.
- Una línea de comandos mala dice qué está mal en una primera línea antes
  de la ayuda (sigue con código 2).
- **`-t` por defecto 2** (1 con una sola CPU): silesia 2,3 s → 1,4 s,
  versions 1,4 s → 0,7 s; con 4 u 8 casi no mejora. La salida es la misma
  con cualquier `-t`. La unidad (`OrepParamsDefault`) sigue en 1.

## 0.0.12: la ayuda pedida va a stdout (2026-12-02)

Solo cambia el CLI. `orep -h`, `-?` y `--help` escribían la ayuda en
stderr y terminaban con código 2, como un error de uso (lo encontró
Testillo, el tester de CLI del servidor, al revisarlo a mano). Ahora la ayuda
pedida va a stdout con código 0; `--version` es nuevo (`OREP 0.0.12`,
código 0). Una línea de comandos mala sigue igual: la ayuda en stderr y
código 2. Antes, cualquier `-h...` (por ejemplo `-hx`) contaba como ayuda;
ahora solo las formas exactas. `tests/orep.sh` lo comprueba.

## 0.0.11: CLI sin stderr (issue #2, 2026-11-25)

Solo cambia el CLI (`src/orep/orep_cli.lpr`); la unidad, el core en C y el
formato son los de 0.0.10. Con los métodos `<stdin> <stdout>` de FreeArc
(`unpackcmd = orep -d - - <stdin> <stdout>`), FreeArc 0.67 arranca el
programa en Windows con `INVALID_HANDLE_VALUE` como stderr. El CLI escribía
el resumen con `WriteLn(StdErr)` con `{$I+}`: el encode o decode salía
bien, pero terminaba con un runtime error y código distinto de 0, y FreeArc
decía "general (de)compression error". Con `-q` no pasaba. Ahora el CLI
compila con `{$I-}` (los errores de los datos siguen siendo excepciones).
En Linux no se reproduce (un stderr cerrado no hace fallar al RTL), así que
se verificó a mano con FreeArc 0.67.1 en la VM win10: comprimir y probar por
stdio y por archivos, `All OK`.

## 0.0.10: pruebas antes de congelar el formato (2026-11-20)

Antes de congelar el formato se probó lo que nunca se había probado, y se
cerraron los puntos que la especificación dejaba abiertos.

- **Formato 4:** la cabecera lleva un varint de flags (hoy 0). Un decoder
  rechaza un flag que no conoce como "versión no soportada", así que una
  función futura que el decoder viejo no pueda ignorar se marca sin una
  versión nueva. Los streams de la versión 3 (0.0.4–0.0.9, pre-releases) ya
  no se leen. Los bloques son los mismos que en 0.0.9 (mismos matches y
  literales; cambia el relleno, que depende de la posición en el stream).
- **Especificación sin huecos:** todo varint tiene a lo sumo 5 bytes y un
  valor menor que 2^32, salvo el total del final (10 bytes, menor que
  2^64); se aceptan formas más largas de lo necesario dentro de ese límite;
  el orden de los chequeos de la cabecera fija qué error se da; un decoder
  en streaming deja al llamador lo que siga al final.
- **Arreglos:**
  - `OrepDecReset` tras una cabecera leída y rechazada (por ejemplo por el
    límite de memoria) podía quedarse con la memoria de otro chunk y
    escribir fuera de ella con el stream siguiente. Ahora la memoria se
    guarda solo si se hizo para ese chunk y ese ring.
  - Un fallo de memoria a medias en la cabecera ya no pierde memoria.
  - En 32 bits, `OrepEncodeBuf`/`OrepDecodeBuf` con salidas de más de
    2 GiB daban la vuelta al duplicar el buffer; ahora devuelven
    `OREP_E_MEM`.
  - Un `A` de bloque de 2^32 o más se truncaba y se aceptaba; ahora se
    rechaza (también los varints de bloque de más de 5 bytes y un total de
    más de 64 bits).
  - Con ventanas de menos de 16 bytes el período de un ancla forzada podía
    ir más atrás que la ventana; ahora se limita a la ventana.
  - El núcleo en C suponía una CPU little-endian (CRC, hash de gram, largo
    de los matches): ahora lee en little-endian en cualquier CPU. Y
    `orep_vselect` recibe `cap` y `mcap` como 64 bits: FPC en ppc64
    big-endian pasaba los argumentos de 32 bits en la pila en la otra
    mitad.
- **Pruebas nuevas** (ver Pruebas).

## 0.0.9: un hilo más rápido y nada que perder contra REP (2026-11-20)

Lo que quedaba de 0.0.8 en la matriz de PArc (12 entradas, `-m1`…`-m9`,
1 y 4 hilos): 36 casos más grandes que REP (todos < 0,1 %, la mayoría en
`-m1`/`-m2`), TILIN.tar `-m1` con 4 hilos +8 % de tiempo (OREP corre en
línea cuando el presupuesto está lleno) y más memoria.

- **Velocidad en un hilo, mismos bytes:**
  - la pasada 1 de las anclas arma una máscara de 64 posiciones con
    `cmp`/`adc` (asm en x86_64, solo con anclas ralas: con `-l16` era más
    lenta) y saca sus bits en orden;
  - la sonda tiene un camino rápido (ninguna entrada con el tag);
  - la sonda lista las anclas con candidato y la elección recorre solo esas.

  tilin_512m, `-w96m`, mejor de 5 intercalado, CPU: `-l256 -c1` 1,17 →
  0,94 s, `-l256` 1,30 → 1,08 s, `-l512` 1,02 → 0,81 s, `-l64` 2,67 →
  2,47 s.
- **Tamaño:** el período en las anclas forzadas (arriba), `-r` para tor, y
  `-c2` en vez de `-c1` en el `-m1` de PArc (con lo anterior cuesta casi
  lo mismo). En la matriz de PArc (sin TILIN.tar): 13 casos de 198 más
  grandes que REP, todos < 0,05 %; el total de cada nivel le gana a REP
  (−0,02 a −0,19 %) y a 0.0.8 (−0,00 a −0,02 %).
- **Memoria:** tabla de tamaño exacto y sin el slot de más en línea:
  tilin_512m `-w96m -l256`, 145 → 133 MB.

Dentro de PArc (presets `orep:96m:l256:c2:r512` en `-m1` y
`orep:96m:l256:r512` en `-m2`), TILIN.tar `-m1` con 4 hilos: REP 5,71 s,
OREP 0.0.8 6,05 s, 0.0.9 5,71 s, con menos CPU (20,7 s contra 21,9 s de
REP) y menos bytes.

## Números de 0.0.3 (2026-11-18)

Contra REP (`-mrep:96m`), con el lzma de `parc -m4` detrás, OREP `-w96m`:

| corpus | REP | OREP 0.0.3 (`-l64`, defaults) | OREP 0.0.3 `-l32` |
|---|---:|---:|---:|
| zpaqstd-history.tar | 6.330.866 | 6.196.536 (**−2,12 %**) | 6.130.784 (**−3,16 %**) |
| versions.tar | 5.440.237 | 5.367.412 (**−1,34 %**) | 5.317.780 (**−2,25 %**) |
| silesia.tar | 54.769.356 | 54.158.366 (**−1,12 %**) | 53.963.072 (**−1,47 %**) |
| enwik8 | 30.338.496 | 30.232.499 (**−0,35 %**) | 29.997.573 (**−1,12 %**) |
| game-assets.tar | 303.520.426 | 303.280.014 (**−0,08 %**) | 303.508.638 (−0,00 %) |
| tilin_512m.tar | 255.185.911 | 254.908.393 (**−0,11 %**) | 255.183.951 (−0,00 %) |

(0.0.2 con sus defaults: −1,31, −0,85, −0,80, −0,25, −0,05 y −0,03 %.)
Lo que aportó cada cambio, contra 0.0.2:

- **Cuatro candidatos** (`-l64 -a4 -c4`): silesia −0,27 %, history −0,41 %,
  versions −0,25 %, enwik8 −0,03 %, juegos −0,03 %. Más anclas en vez de
  más candidatos (`-s16`, cuatro veces más) daba menos (−0,30 / −0,30 /
  −0,17 / −0,02 %) y cuadruplicaba la tabla. Menos anclas (`-s2`) perdía
  hasta 0,76 %.
- **Alineación por bloque**: deja `-a1` en el texto y `-a4` en lo binario;
  con `-l32` gana en todo (en 0.0.2, `-l32 -a1` perdía 0,55 % en silesia).

Tiempo (4 hilos, mejor de 5 intercalado, máquina compartida, tilin_512m,
`-l512`): 0.0.2 0,55 s; 0.0.3 0,65 s (`-c1 -a4`: 0,59 s); REP 0,77–0,83 s.
`-l64` cuesta ~4 veces `-l512` y `-l32` ~8 veces, sobre todo por la tabla.

## Números de 0.0.1 (2026-11-17)

Contra REP de FreeArc'Next 0.11 (`-mrep:96m`, su default `-l512`), cada
salida comprimida con lzma igual al de `parc -m4`
(`lzma:96m:normal:16:mc8:lc4`, simulado con
`xz --format=raw --lzma1=dict=96MiB,lc=4,lp=0,pb=2,mode=normal,nice=16,mf=hc4,depth=8`).
OREP con `-w96m` y los defaults (`-l64 -a4`):

| corpus | sin preproc. | REP | OREP | contra REP |
|---|---:|---:|---:|---:|
| zpaqstd-history.tar | 6.475.595 | 6.330.866 | 6.247.803 | **−1,31 %** |
| versions.tar | 5.474.742 | 5.440.237 | 5.393.973 | **−0,85 %** |
| silesia.tar | 54.704.070 | 54.769.356 | 54.333.022 | **−0,80 %** |
| enwik8 | 30.339.891 | 30.338.496 | 30.261.237 | **−0,25 %** |
| pja.tar | 1.371.469 | 1.361.970 | 1.360.143 | **−0,13 %** |
| game-assets.tar | 303.578.873 | 303.520.426 | 303.365.351 | **−0,05 %** |

Con texto y versiones rinde más `-l32 -a1`: history −1,90 %, versions
−1,44 %, enwik8 −0,98 %, pja −0,56 %; en binarios (silesia, juegos) es peor
que `-a4`. Por eso PArc puede usar `-l32 -a1` en su grupo de texto y
`-l64 -a4` en el binario.

Con un lzma fuerte detrás (el de `parc -m7`: `lzma:64m:max`, bt4 con nice
273, simulado con `--lzma1=dict=64MiB,...,nice=273,mf=bt4`) los matches
cortos sobran, porque lzma ya los encuentra. Contra `-mrep:512m`:

| corpus | REP | OREP `-l512 -a4` | OREP `-l512 -a4 -s16` | OREP `-l64 -a4` |
|---|---:|---:|---:|---:|
| silesia.tar | 48.615.525 | **−0,47 %** | | +1,15 % |
| tilin_512m.tar | 249.113.518 | **−0,03 %** | | +0,21 % |
| versions.tar | 4.660.290 | +0,11 % | +0,05 % (empate) | +1,84 % |
| zpaqstd-history.tar | 5.381.975 | +0,13 % | −0,00 % (empate) | +2,18 % |

**Parámetros sugeridos para PArc**, según el lzma que va detrás:

| preset de PArc | lzma | OREP |
|---|---|---|
| -m1, -m2 (`rep:96m:256:c256`, rápidos) | tor / LZ propio | 0.0.9: `-w96m -l256 -c2 -r512` (-m1) y `-w96m -l256 -r512` (-m2) |
| -m3 .. -m5 (y `4x4:lzma:24mb`) | normal, dict 16–96 MB | 0.0.3: `-w96m -l64` (defaults), o `-l32` si sobra tiempo; grupo de texto `-l32` |
| -m6 .. -m9 | `max`, dict menor que la ventana | 0.0.4: `-w<ventana> -l512 -a4 -s8` |

Lo que se aprendió en el camino:

- **La alineación pesa.** Quitar un match de largo cualquiera corre la
  posición de todo lo que sigue, y lzma modela la posición (pb2). Con largos
  múltiplos de 4 silesia pasa de +0,29 % a −0,66 % contra REP; el relleno
  que alinea los literales después de las columnas lo lleva a −0,80 %.
  `-a16` es peor que `-a4` en todos.
- **Las columnas cuestan poco** (silesia `-l512`: 41 KB comprimidas de
  54,8 MB). La pérdida de un dedup delante de lzma está en que se corren las
  distancias entre los datos que quedan y lzma pierde sus rep-matches.
- **Distancia mínima (`-D`).** Dejarle a lzma los matches que alcanza solo
  no ayudó en estos corpus; queda como opción.
- **tilin_512m** (el corpus de PArc) casi no tiene repeticiones lejanas:
  todo empata (±0,1 %) con lzma de 96 MB y con lzma de 64 MB en `max`.

## Hilos (0.0.2)

`P.Threads` (CLI `-t<n>`): con 2 o más, un hilo coordinador corre la
búsqueda ayudado por `Threads - 1` workers, y el hilo del que llama copia la
entrada del bloque siguiente y escribe la salida del anterior mientras
tanto. **El stream es el mismo con cualquier número de hilos** (lo verifica
`tests/orep.sh` con 1, 2, 3, 4 y 8, y con el build de referencia). Si un
hilo no se puede crear, sigue con los que tiene; sin thread manager
(programa Unix sin `cthreads`) usa solo el hilo del que llama.

(Desde 0.0.15 la sonda va en dos franjas y hay una tarea más, el CRC; ver
arriba.) La búsqueda de un bloque va por segmentos de 64 KiB, y cada segmento pasa
por tres etapas:

1. **Anclas**, en paralelo. Son locales al segmento (el gear hash y la
   cuenta de anclas forzadas empiezan en cada segmento). La pasada no tiene
   saltos: primero las anclas naturales, después se intercalan las forzadas.
2. **Tabla** (sonda e inserción), un segmento por vez y en orden, así que
   la tabla termina igual que con un hilo.
3. **Verificación y elección**, un segmento por vez y en orden. Cada ancla
   que no cae dentro de un match ya elegido se verifica (largos adelante y
   atrás del mejor candidato, acotados a lo que hace falta para decidir) y
   se decide con esos largos; un match aceptado se extiende del todo.

**Verificar solo lo que se elige (0.0.8).** Hasta 0.0.7 la verificación
era una etapa aparte, en paralelo, que verificaba todas las anclas; la
elección después saltaba las que caían dentro de un match ya elegido, que
en datos redundantes son la mayoría. Ahora la elección verifica cada ancla
justo antes de mirarla, así que esas no se verifican nunca. Mismos bytes.
En TILIN.tar (1,8 GB, `-w96m`), con 1 hilo: `-l256 -c1` 5,15 → 4,21 s,
`-l256` 5,80 → 4,44 s, `-l64` 16,8 → 8,9 s; con 4 hilos el CPU baja
9–19 %. Sin ayudantes (1 hilo, o `OnWorkerTryBusy` sin fichas libres) las
tres etapas corren seguidas, sin lock.

**Pipeline sin barreras (0.0.7).** Hasta 0.0.6 cada tramo de 8 segmentos
hacía las fases 1–3 con una barrera entre cada una (la tabla repartida en
shards de buckets) y después la elección; con 8 ítems por fase los hilos se
esperaban entre sí y el CPU con 4 hilos era 2,3 veces el de 1 hilo. Ahora
hay hasta `2 × hilos + 2` segmentos en vuelo y cada hilo toma, con un
lock, la tarea más urgente: la sonda del siguiente segmento (solo el hilo
que conduce la búsqueda la hace, así la tabla queda en sus cachés y cerca
de su memoria: con la sonda rotando entre hilos tardaba el doble), la
elección del siguiente (con su verificación desde 0.0.8; antes, una
verificación aparte), o las anclas de un segmento nuevo si hay lugar. El que no tiene nada gira `SpinUs` y después duerme
hasta que otra tarea termine. Mismos bytes que con un hilo.

**Presupuesto de hilos (0.0.5).** `P.OnWorkerBusy` / `P.OnWorkerIdle`
(con `P.HookCtx`) son callbacks opcionales: los llaman los hilos de OREP
(workers y coordinador) al empezar a trabajar y antes de bloquearse a
esperar, para que un programa con un presupuesto global de hilos (PArc,
`PARC_THREADS`) tome y devuelva una ficha por hilo. `Busy` puede bloquear
hasta que haya ficha: un worker se suma a un trabajo solo mientras quedan
ítems, así que la búsqueda nunca espera a uno que todavía no llegó. La
espera activa corta entre trabajos cuenta como ocupado. `tests/orep_api.lpr`
lo prueba con 5 hilos y 2 fichas: mismos bytes, nunca más de 2 ocupados.

**Presupuesto, segunda vuelta (0.0.6).** Lo que midió PArc con 0.0.5: con
hilos, OREP quedaba más lento que en línea, porque los workers giraban con
la ficha tomada entre trabajos y el hilo del que llama esperaba al
coordinador con la suya. Tres agregados, todos opcionales:

- `P.SpinUs` (CLI `-y`): cuánto gira un hilo ocioso antes de devolver la
  ficha y dormir, en microsegundos (por defecto 2000; 0 = enseguida).
- `P.OnCallerWaitBegin` / `End`: van alrededor de las esperas del hilo del
  que llama (dentro de `OrepEncRun`, `OrepEncReset`, `OrepEncEnd`), solo si
  de verdad va a bloquear, para que devuelva su ficha mientras tanto.
  **Si el que llama tiene ficha y el presupuesto se puede agotar, hacen
  falta** (o `OnWorkerTryBusy`): si no, el que llama espera a un
  coordinador que espera la ficha del que llama (deadlock; se reprodujo
  con 4 encoders y 4 fichas).
- `P.OnWorkerTryBusy` (no bloquea, `True` = tomó una ficha): ningún hilo de
  OREP espera una ficha. Al empezar cada bloque, el que llama pide una para
  el coordinador; si no hay, busca el bloque él mismo. Después, el que
  busca pide fichas para sus ayudantes, despierta solo a esos y las
  devuelve al terminar el bloque (desde 0.0.7; en 0.0.6, por tramo). Con
  el presupuesto lleno funciona como `Threads = 1`; con fichas libres las
  usa.

Medido con `tools/scoreboard/orep_budget_bench.lpr` (N encoders a la vez sobre tilin_512m,
`-w96m -l256`, compartiendo 4 fichas; cada hilo que llama tiene una;
segundos de pared, Xeon compartido, dos corridas):

| | 1 hilo (en línea) | 4 hilos, Busy + caller, `SpinUs 2000` (la espera de 0.0.5) | 4 hilos, `SpinUs 0` + caller | 4 hilos, `TryBusy` + caller, `SpinUs 200` |
|---|---:|---:|---:|---:|
| 4 encoders (presupuesto lleno) | 1,97–2,12 | 4,72–5,00 | 2,82–2,90 | **2,03–2,08** |
| 1 encoder (fichas libres) | 1,66–1,89 | 1,22 | 1,54–1,73 | **1,15–1,24** |

Recomendación para PArc: `Threads = 4`, `OnWorkerTryBusy`, los dos hooks
del que llama y `SpinUs = 200`. Los bytes son los mismos en todos los casos
(y los mismos que 0.0.5).

Con hilos, el ring del encoder tiene un slot más que el del decoder, para
que el hilo del que llama pueda llenar el siguiente mientras la búsqueda
lee el más viejo (en línea la búsqueda termina antes; desde 0.0.9 ese
slot solo se reserva con `Threads >= 2`). Los workers esperan girando, después con yield y recién después
duermen (despertar un hilo cuesta ~0,5 ms en esta máquina).

Tiempos de pared (Xeon E5 v4 con carga de otros agentes, mejor de 3,
tilin_512m, `-w96m`):

| | 1 hilo | 4 hilos | 8 hilos | REP (FreeArc'Next, ~5 hilos) |
|---|---:|---:|---:|---:|
| `-l512` | 1,5 s | **0,57 s** | 0,53 s | 0,77–0,81 s (`rep:96m`) |
| `-l256` | 1,7 s | **0,70 s** | 0,62 s | 0,73 s (`rep:96m:256:c256`) |
| `-l64` | 3,2 s | 1,46 s | 1,4 s | — |

TILIN.tar entero (1,86 GB), `-l512 -t4`: 2,33 s y 1.343.009.625 bytes de
salida, contra 2,54 s y 1.415.525.869 de REP 96m (y 155 MB de RSS contra
245 MB). Con `-l64` la búsqueda es más cara (la tabla tiene una entrada cada
~8 bytes y escala mal entre los dos sockets de esta máquina); en los presets
donde rinde (lzma normal) lzma tarda cien veces más que OREP.

Tamaño final con TILIN.tar entero y el lzma de `parc -m4`: REP 96m
1.017.365.357; OREP `-l512` 1.014.676.387 (−0,26 %), `-l256` 1.014.652.985
(−0,27 %), `-l64` 1.012.323.242 (−0,50 %).

El decoder saca 0,7–1 GB/s.

## Pruebas

`tests/orep.sh`: idas y vueltas con varios parámetros (incluidas ventanas de
64 KiB que dan muchas vueltas al ring), nativo == referencia byte a byte,
stdin/stdout, límite de memoria y 300 streams truncados o dañados (ninguno
cuelga ni se decodifica mal). Los seis binarios del release (Linux
x86_64/x86/arm64 con qemu, Windows x64/x86 con wine y en un Windows 10
real, macOS en CI) dan el mismo stream. Desde 0.0.10 también corre:

- `tests/orep_edge.sh` (`orep_edge.lpr`, ~11 millones de chequeos, nativo y
  referencia): tamaños justo en los bordes de chunk, ventana y ring, flush
  en cada posición, buffers de 1 byte, Peek/Skip, reset y reuso,
  streams concatenados y cortados en cada byte, flags y versiones.
- `tests/orep_fuzz.sh` con `tests/orep_spec.py`: un decoder en Python
  escrito solo desde la especificación arma streams con los CRC bien
  calculados y campos hostiles (unas 60 mutaciones de estructura), y los
  dos binarios tienen que dar el mismo veredicto y los mismos bytes.

Aparte, porque llevan más tiempo o herramientas:

- `tests/orep_big.sh` (con `tests/orep_bigsrc.c`): streams de 5 y 9 GiB,
  con repeticiones que cruzan 2^31, 2^32 y 2^33, ventanas de 1 y 2 GB, en
  x86_64 y en i386 (mismos bytes).
- `tests/orep_afl.sh` (con `tests/orep_afl.lpr`): fuzzing guiado por
  cobertura con AFL++ en frida_mode (cobertura sobre el binario, porque FPC
  no se puede instrumentar). El harness decodifica de una vez y en
  streaming con trozos raros (mismo veredicto y mismos bytes), usa
  Peek/Skip, Reset y reuso, y hace idas y vueltas con parámetros sacados de
  la entrada (ventanas chicas, flush en cualquier punto). Cualquier
  diferencia, error de runtime o excepción es un crash. Después repasa
  cada caso de la cola con valgrind y un build con `cmem` y chequeos de
  rango. Primera campaña (2026-11-21, 0.0.10, formato 4 congelado): 8
  instancias durante 2 horas, 14,5 millones de ejecuciones, 5.072 casos
  distintos en la cola, **0 crashes, 0 cuelgues, 0 errores de valgrind**.
  La cobertura dejó de crecer en la segunda hora. En el decoder quedaron
  sin ejecutar solo las ramas de fallo de memoria; del encoder, los hilos
  (el harness usa uno) y `OrepEncReset`, que cubre `orep_edge.sh`.
- `tests/orep_be.sh`: powerpc64 big-endian con qemu-user (los dos builds;
  mismos bytes que x86_64 y decodificación cruzada). El compilador cruzado
  se armó sin root; la receta está al final del script.
