# API embebible de `-m6` (`osrep_m6.pas`)

**Desde 0.0.16 (2026-11-26).** Para programas que llevan OSREP adentro, como
PArc (reemplazo de su etapa `srep`, GPL). Este documento describe la 1.3.2. Desde la 1.0.0 la
interfaz es estable en toda la serie 1.x (README, *Stability*).
Es `-m6` (formato `.osr` v7, congelado) de memoria a memoria, en una unidad Pascal con los fuentes en C
que se pueden copiar a otro repo, como `src/orep`. No reemplaza a
`libosrep` (la librería con ABI de C de `docs/osrep-library.md`): es otra
puerta al mismo encoder y decoder. Esta unidad escribe v7, y v8 con las
funciones de `-m7`; lee los dos. Un stream v6 da `OSREP_M6_E_VERSION`.

## Uso

```pascal
uses osrep_m6;
var P: TOsrepM6Params; Cap, Len, Orig: QWord; R: LongInt;

OsrepM6ParamsDefault(P);          { -l512, --align=16, bloques de 8 MiB, sin digest }
Cap := OsrepM6Bound(SrcLen, P);   { el stream nunca pasa de esto }
R := OsrepM6Encode(Src, SrcLen, Dst, Cap, Len, P);

R := OsrepM6OrigSize(Stream, StreamLen, Orig);
R := OsrepM6Decode(Stream, StreamLen, Out, Orig);   { Out de Orig bytes exactos }
```

- Devuelve `OSREP_M6_OK` o un código (`OsrepM6ErrorText`, y el mensaje en
  `OsrepM6LastError`, por hilo). No lanza excepciones.
- Sin estado global: varias llamadas pueden correr a la vez en hilos
  distintos.
- Tamaños de 64 bits. Probado con 6,5 GiB y repeticiones que cruzan 2^31,
  2^32 y 3·2^31 (`tests/osrep_m6_big.sh`).
- El stream es un `.osr` v7 normal: `osrep -d` lo decodifica y
  `OsrepM6Decode` decodifica los del CLI. Con los mismos parámetros, los
  bytes son los de `osrep -m6 -l<MinLen> --align=<Align> -b<BlockSize>`
  (más `-hash-` sin digest).

### Parámetros (`TOsrepM6Params`)

| campo | default | rango | qué hace |
|---|---|---|---|
| `MinLen` | 512 | 32..65536 | match más corto. 512 delante de lzma/zstd/plz; 64 delante de un LZ sin modelo; 32 sin backend |
| `Align` | 16 | 1..4096 | los largos son múltiplos de `Align`: 16 no corre la posición módulo 16 que modela lzma; 1 sin backend |
| `BlockSize` | 8 MiB | 64 KiB..256 MiB | bloque de literales del stream; no cambia los matches |
| `Threads` | 1 | ≥ 0 | hilos de la búsqueda al comprimir (hasta 0.1.0 se ignoraba): 1 no crea ninguno, 0 es uno por CPU hasta 8, máximo 64. El stream es el mismo con cualquier valor. En Unix el programa necesita `cthreads`; sin él sigue en el hilo que llama. Descomprimir usa uno |
| `Digest` | no | | VHASH-128 por bloque. Sin él quedan los CRC-32C de la tabla y de cada bloque |
| `ShortLen` | 0 | 0, 32..`MinLen` | 0 = no. También toma repeticiones desde este largo si su origen está a más de `Window` bytes en los literales. Decide el tamaño del índice en lugar de `MinLen` |
| `RepLen` | 0 | 0, ≥ 16 | 0 = no. Después de una coincidencia, repeticiones de este largo a la misma distancia |
| `ShortAlign` | 1 | 1..4096 | `Align` para las dos anteriores |
| `Window` | 0 | | alcance del backend, en bytes, para `ShortLen` |

Los cuatro últimos son de 0.2.0 y los llena
**`OsrepM6ParamsFor(P, obXz | obZstd | obZpaq)`**: lo mismo que `--for` del CLI.
Un programa que llena el registro a mano, sin `OsrepM6ParamsDefault`, tiene que
ponerlos en 0.

```pascal
OsrepM6ParamsFor(P, obXz);
P.Window := DictSize;      { el diccionario real de lzma, si no es 64 MiB }
P.ShortLen := 128;         { menos memoria y menos CPU; ahorra menos }
```

## `-m7`: repeticiones con cambios (1.1.0)

```pascal
OsrepM7ParamsDefault(P);          { -l128, --align=16, bloques de 32 MiB }
Cap := OsrepM7Bound(SrcLen, P);
R := OsrepM7Encode(Src, SrcLen, Dst, Cap, Len, P);
R := OsrepM6DecMemOf(Stream, StreamLen, Mem);       { memoria para descomprimir }
R := OsrepM6Decode(Stream, StreamLen, Out, Orig);   { la misma de siempre }
```

- **El formato v8 está congelado desde la 1.3.0:** toda la serie 1.x lee estos
  streams. Los de la 1.1.x eran un borrador y ya no se leen
  (`OSREP_M6_E_DATA`); la 1.2.0 los lee.
- Usa el mismo registro, con `ShortLen` y `RepLen` en 0 (si no,
  `OSREP_M6_E_ARG`). Los bytes son los de `osrep -m7` con los mismos parámetros.
- El stream puede ser mayor que el de `-m6`; lo que baja es el tamaño después
  de xz o zstd.
- Si las diferencias no caben en `OsrepM7Bound`, escribe un stream v7. Solo lo
  hemos visto con datos hechos a propósito. El progreso vuelve entonces a
  empezar.
- `-m7` comprime en 4 pasadas. `OsrepM7EncMem` es la cota de memoria: con
  104 MB y un hilo, 811 MB de cota y 180 MB medidos.
- **`OsrepM6DecMem` no vale para v8:** el decoder guarda además las diferencias
  de un bloque. `OsrepM6DecMemOf` lo calcula del stream, v7 o v8.

## `-m0` a `-m5`: `osrep_v6.pas` (1.2.0)

La misma forma de API para el formato v6, con o sin `-dup`. Es la puerta
pública a esos métodos: `EncodeToStream`, `TArchiveReader` y `BuildDedup` son
internos y pueden cambiar en cualquier versión.

```pascal
uses osrep_v6, osrep_m6;          { los códigos son los de osrep_m6 }
var P: TOsrepV6Params;

OsrepV6ParamsDefault(P, 3);       { lo que usa `osrep -m3`, con un hilo }
P.Dup := True;                    { -dup; -m1 y -m2 lo hacen siempre }
Cap := OsrepV6Bound(SrcLen, P);
R := OsrepV6Encode(Src, SrcLen, Dst, Cap, Len, P);
R := OsrepV6OrigSize(Stream, StreamLen, Orig);     { el tamaño final, con -dup también }
R := OsrepV6Decode(Stream, StreamLen, Out, Orig);
```

- Los bytes son los de `osrep` con las mismas opciones: `MinLen` es `-l`,
  `BlockSize` `-b`, `ChainDepth` `-a`, `Stride` `-c`, `Seed` `--seed` y
  `Digest` = `False` es `-hash-`. Por defecto el digest está **activo**, como
  en el programa y al revés que en `osrep_m6`.
- `OsrepV6Bound` es una cota exacta por bloque. Con los valores por defecto,
  1,5 veces la entrada: un match de 4 bytes puede costar 6. En el peor caso
  que probamos, el stream ocupa el 99 % de la cota.
- `OsrepV6*` lee solo v6 y `OsrepM6*` solo v7 y v8. Con un stream de la otra
  dan `OSREP_M6_E_VERSION`, así que se puede probar una y después la otra.
- En memoria no usa archivos. Con `-dup`, descomprimir guarda en memoria, además de la
  salida, los datos sin duplicados; comprimir, solo la lista de trozos.
- Progreso y cancelación, igual que abajo, en 1 pasada. Mientras `-dup` busca
  los trozos solo se consulta la cancelación.

## De archivo a archivo (1.2.0)

Para descomprimir sin tener el stream ni la salida en memoria, de un `TStream`
a otro:

```pascal
R := OsrepM6OrigSizeStream(Src, Orig);              { no mueve la posición de Src }
R := OsrepM6DecodeStream(Src, Dst, Orig, MaxMem);   { MaxMem = 0: sin límite }
```

`OsrepV6OrigSizeStream` y `OsrepV6DecodeStream` son iguales, para v6.

- El stream va de la posición de `Src` a su final. La salida se escribe desde la
  posición de `Dst`, que al terminar queda después del último byte.
- **`Dst` tiene que poder leerse y moverse** (`fmCreate` sirve): en lugar de
  guardar en memoria lo que se repite, el decoder lo relee de ahí. No crea
  archivos temporales, tampoco con `-dup`.
- `Src` tiene que tener tamaño y poder moverse (una tubería no sirve). Queda en
  su final o, si la llamada falla, donde estaba: se puede probar una unidad y
  después la otra.
- **`Dst` nunca se acorta.** Si era un archivo más largo, pon
  `Dst.Size := Dst.Position` al terminar. `Src` y `Dst` no pueden ser el mismo
  `TStream` (`OSREP_M6_E_ARG`) ni el mismo archivo.
- Memoria: con v7 y v8, un bloque, sus diferencias y 9 MiB; con v6, unos dos
  bloques y 32 bytes por cada match de un bloque y, con `-dup`, 9 MiB y 5 veces
  la lista de trozos. Un programa de 32 bits con
  2,6 GB midió 18 MB con `-m6`, 49 con `-m7` y 30 con `-m1`.
- `MaxMem` da `OSREP_M6_E_MEM` si no alcanza. Con lo que escribe
  OSREP, antes de escribir nada; un stream v6 ajeno, con matches de un bloque a
  otro, puede darlo a mitad de la salida.
- **`OSREP_M6_E_IO` = 8** (nuevo): falló la lectura o la escritura de un
  `TStream`, por ejemplo con el disco lleno. No es un stream dañado.
- `Orig` se comprueba igual que en memoria (`OSREP_M6_E_DST`), y valen el
  progreso, la cancelación y los demás códigos.
- Si falla, `Dst` puede tener parte de la salida.

## Cuánta memoria hace falta, y límite de distancia (1.3.1)

```pascal
var Info: TOsrepM6Info;

R := OsrepM6Info(Stream, StreamLen, Info);       { en memoria }
R := OsrepM6InfoStream(Src, Info);               { de un TStream: no lo mueve }
R := OsrepV6DecodeStreamMem(Src, Mem);           { v6: solo la memoria }
```

- `Info.DecodeStreamMem` es lo que necesita `OsrepM6DecodeStream`, e
  `Info.DecodeMem` lo que necesita `OsrepM6Decode` además de los dos buffers.
  Con `MaxMem` igual a esa cifra, `DecodeStream` no da `OSREP_M6_E_MEM`.
- También trae el tamaño original, los bloques, el bloque más grande y la
  distancia más larga (`MaxDistance`). En v8 son los límites declarados; en
  v7 se calculan recorriendo la tabla.
- **`Info.Version` dice si `OsrepM7Encode` escribió v8 o tuvo que escribir v7.**
- En v6, `Mem` = 0 es «no se sabe antes de descomprimir»: matches de un bloque a
  otro, que OSREP no escribe (sí Omega SREP).
- **`TOsrepM6Params.MaxDistance`** (`--max-distance`; 0 = sin límite): ninguna
  repetición viene de más atrás que esos bytes. Sirve si tu lector guarda solo
  el final de la salida. No baja la memoria de `OsrepM6DecodeStream`, que la relee
  de `Dst`, ni la de comprimir. **Es un campo nuevo del registro:** llénalo con
  `OsrepM6ParamsDefault` u `OsrepM6ParamsFor`, como siempre.
- Una lista de trozos de `-dup` dañada da `OSREP_M6_E_DATA`. Hasta la 1.3.0
  podía dar `OSREP_M6_E_DST`, u `OsrepV6OrigSize` un tamaño falso.

## Progreso y cancelación (0.2.1)

En `osrep_format`:

```pascal
procedure MiProgreso(User: Pointer; Pass, Passes: LongWord; Done, Total: QWord);
function MiCancelar(User: Pointer): LongInt;   { distinto de 0: cancelar }

OsrepSetHooks(@MiProgreso, @MiCancelar, @MiEstado);   { cualquiera puede ser nil }
R := OsrepM6Encode(...);        { OSREP_M6_E_CANCELLED = 7 si se canceló }
OsrepClearHooks;
```

- Son del hilo que los pone, y se llaman solo en ese hilo, aunque `Threads`
  sea mayor que 1. No deben lanzar excepciones ni cambian el stream.
- `-m6` comprime en 3 pasadas (con una entrada muy chica, solo se avisa de la
  última) y descomprime en 1. En cada pasada `Done` no retrocede y termina en
  `Total`.
- Si se cancela, la salida queda a medias: hay que descartarla.
- También valen para `osrep_v6` y para `OsrepRunArgs`, que devuelve 7.

## Ejecutables estáticos en Linux

Con Free Pascal 3.2.2, un ejecutable estático falla ("Access violation") en
cuanto arranca un hilo: `cthreads` carga la biblioteca de hilos con `dlopen`.
Compila con **`-dOSREP_NO_THREADS`** (0.2.1): todo corre en el hilo que llama y
los streams son los mismos (`tests/static_linux.sh`).

## Memoria

Aparte de la entrada y la salida:

- **Encoder: `OsrepM6EncMem(SrcLen, P)`**, una cota. El índice
  (`2^t` buckets de 24 bytes, con `2^t` ≥ entradas/2 y una entrada cada
  `MinLen/2` bytes: 4,7–9,4 % de la entrada con `-l512`), el filtro de bits
  (~0,8–1,6 %; hasta 0.0.17, la mitad), la lista de matches (24 bytes por
  match, contada en su peor caso, `SrcLen/MinLen`, y con el crecimiento por
  duplicación) y dos trozos de 256 KiB en curso (desde 0.0.18: las
  posiciones que vale la pena buscar, 16 bytes cada una; en el peor caso
  todas, ~25 MB; con `Threads` > 1, por cada hilo). Medido el 2026-11-26
  (0.0.16, un hilo, antes de los cambios de 0.0.18) con 6,5 GiB y `-l512`: pico de 416 MB anónimos contra una cota de 1.353 MB;
  con 300 MB, 26 contra 73 MB.
- **Decoder: `OsrepM6DecMem`**, ~1 MiB: cuatro cursores de 64 KiB sobre el
  stream. Escribe en el búfer de salida y copia las fuentes de los matches de
  ahí mismo, así que no guarda páginas ni bloques. Con digest, más un bloque.
  Medido (0.0.16): 1 MB con 6,5 GiB.

Con `OsrepM6ParamsFor` el índice crece: una entrada cada 16 bytes con `obXz` y
`obZstd`, y cada 32 con `obZpaq`. La cota de `OsrepM6EncMem` cuenta la lista de
coincidencias en su peor caso, que con `RepLen` = 16 son 4,5 veces la entrada;
lo que se usa de verdad está lejos de eso.

## Archivos para copiar

`scripts/build_osrep_unit.sh` arma `osrep-unit-<ver>.tar.gz`:

- `src/pascal/`: `osrep_m6`, `osrep_near` (desde 1.1.0), `osrep_encoder`, `osrep_decoder`,
  `osrep_format`, `osrep_tempfile` (desde 0.1.2), `osrep_crc`,
  `osrep_vhash`, `osrep_aes`; para `-m0` a `-m5`, `osrep_v6` y
  `osrep_dedup`; y para la línea de comandos como función, `osrep_cli` y
  `osrep_dedup`;
- `src/c/`: `osrep_lr.c`, `osrep_match.c`, `osrep_vhash_nh.c`,
  `osrep_crc_native.c` y, solo para `osrep_v6` y `osrep_cli`, `osrep_cdc.c` (no llaman a
  la libc);
- `obj/`: esos cinco objetos con el target en el nombre
  (`osrep_lr-win64.o`), para linux-x86_64, linux-x86, linux-arm64, win64 y
  win32. Las unidades del paquete eligen el suyo al compilar, así que basta
  un `-Fo<pkg>/obj` (desde 0.0.22). `obj/<target>/` tiene los mismos con el
  nombre simple. Para otro target hay que compilar `src/c`;
- `LICENSE` (MIT), `VERSION`, `README.md`.

Con `-dOSREP_NO_NATIVE` todo es Pascal y no hace falta ningún objeto: mismos
streams, más lento.

## Pruebas

Los conteos son los de 0.0.16 (2026-11-26); 0.1.1 sumó pruebas de `Threads`.

- `tests/osrep_m6.sh`:
  - `tests/osrep_m6_test.lpr self` con el build nativo y el de referencia
    (150.108 checks): ida y vuelta de 5 juegos de parámetros × 4 tipos de
    entrada × 6 tamaños, la cota, búfer de salida corto, búfer de decodificar
    de otro tamaño, todos los truncados y bytes cambiados (en streams
    chicos; una muestra en los grandes), un byte de más, cabecera v6, y 4
    hilos a la vez;
  - el API y el CLI escriben los mismos bytes (7 corpus × 4 juegos de
    parámetros, nativo y referencia) y cada uno decodifica los del otro;
  - un stream v6 se rechaza.
- `tests/osrep_v6.sh`: lo mismo para `osrep_v6`: 78.769 checks, el peor caso
  de la cota, cancelación en cada fase, los mismos bytes que el CLI con 8
  juegos de opciones y los archivos de muestra de v6.
- `tests/fuzz_v7.sh`: el decoder en su lugar del API corre junto a
  `osrep -d` en cada caso mutado; tienen que dar el mismo veredicto y, si
  aceptan, los mismos bytes (4.000 casos, build con chequeos de rango).
- De archivo a archivo: en las dos suites, los streams válidos y uno de cada
  cuatro dañados se descomprimen también con `*DecodeStream`; tiene que dar el
  mismo código y los mismos bytes que en memoria. Además, errores de lectura y
  de escritura en 120 puntos (`tests/osrep_stream_check.inc`).
- `tests/osrep_m6_big.sh <dir> [6656m]` (aparte; minutos y ~3× el tamaño en
  disco): 6,5 GiB de `tests/orep_bigsrc.c` por archivos mapeados en memoria,
  ida y vuelta, el mismo stream que el CLI y el CLI lo decodifica.
- Mismo stream y mismos bytes al decodificar en linux-x86_64, linux-x86,
  linux-arm64 (qemu), win64 y win32 (wine), y con los objetos del paquete.
