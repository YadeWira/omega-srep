# Benchmarks — OSREP frente a SREP y Omega SREP

## Medición actual (2026-12-24)

OSREP del commit `fc1c479` (0.1.3 más la API 3), SREP 4.01 y Omega SREP 3.0.0.
Xeon E5-2697A v4 **sin turbo**, Linux x86_64, carga de 7 a 10 de otros procesos.
Hilos por defecto de cada programa. Cada fila es la mejor de 3 corridas en
tiempo de pared, con la memoria (RSS) de esa corrida, y todas pasaron la ida y
vuelta con `cmp`. La columna `xz` es el tamaño después de `xz -9 -T1`: es la que
importa, porque estos programas van delante de un compresor.

| archivo | programa | salida | con `xz -9` | comprimir (s) | MB | descomprimir (s) | MB |
|---|---|---:|---:|---:|---:|---:|---:|
| **real64.bin** | sin preprocesar | | 30.398.360 | | | | |
| real64.bin | OSREP `-m6` | 56.661.558 | 30.375.244 | 0,41 | 72 | 0,10 | 11 |
| real64.bin | OSREP `-m3` | 39.551.315 | 34.655.144 | 1,20 | 640 | 1,34 | 47 |
| real64.bin | OSREP `-m5` | 38.083.480 | 33.952.136 | 1,32 | 640 | 1,20 | 43 |
| real64.bin | SREP 4.01 `-m3f` | 58.333.072 | 30.386.460 | 0,26 | 21 | 0,08 | 19 |
| real64.bin | SREP 4.01 `-m5f` | 56.695.344 | 30.381.084 | 0,32 | 21 | 0,08 | 18 |
| real64.bin | Omega 3.0.0 `-m3` | 58.291.120 | 30.393.520 | 0,62 | 21 | 0,29 | 28 |
| real64.bin | Omega 3.0.0 `-m5` | 56.642.607 | 30.381.916 | 0,69 | 22 | 0,29 | 27 |
| **versions.tar** | sin preprocesar | | 4.719.916 | | | | |
| versions.tar | OSREP `-m6` | 28.085.686 | 4.681.952 | 0,51 | 24 | 0,24 | 51 |
| versions.tar | OSREP `-m3` | 44.049.943 | 12.793.568 | 1,51 | 640 | 3,83 | 54 |
| versions.tar | OSREP `-m5` | 39.839.765 | 12.169.884 | 2,70 | 640 | 3,44 | 41 |
| versions.tar | SREP 4.01 `-m3f` | 29.898.944 | 4.700.724 | 0,25 | 24 | 0,19 | 51 |
| versions.tar | SREP 4.01 `-m5f` | 28.341.733 | 4.701.884 | 0,37 | 26 | 0,19 | 51 |
| versions.tar | Omega 3.0.0 `-m3` | 29.862.001 | 4.698.512 | 0,81 | 26 | 0,36 | 94 |
| versions.tar | Omega 3.0.0 `-m5` | 28.296.128 | 4.697.580 | 0,93 | 27 | 0,36 | 127 |
| **silesia.tar** | sin preprocesar | | 48.754.028 | | | | |
| silesia.tar | OSREP `-m6` | 200.555.172 | 48.707.612 | 1,05 | 43 | 0,28 | 16 |
| silesia.tar | OSREP `-m3` | 98.820.980 | 76.319.780 | 3,78 | 690 | 7,12 | 87 |
| silesia.tar | OSREP `-m5` | 90.413.253 | 72.072.012 | 6,99 | 641 | 6,43 | 79 |
| silesia.tar | SREP 4.01 `-m3f` | 204.942.200 | 48.768.432 | 0,79 | 30 | 0,23 | 18 |
| silesia.tar | SREP 4.01 `-m5f` | 200.627.479 | 48.975.072 | 0,91 | 31 | 0,23 | 20 |
| silesia.tar | Omega 3.0.0 `-m3` | 204.875.508 | 48.852.836 | 1,96 | 30 | 0,91 | 41 |
| silesia.tar | Omega 3.0.0 `-m5` | 200.528.467 | 48.991.224 | 2,15 | 31 | 0,92 | 41 |
| **zpaqstd-history.tar** | sin preprocesar | | 5.469.472 | | | | |
| zpaqstd-history.tar | OSREP `-m6` | 33.442.922 | 5.402.564 | 0,83 | 33 | 0,36 | 60 |
| zpaqstd-history.tar | OSREP `-m3` | 79.337.790 | 25.116.552 | 2,67 | 642 | 6,80 | 53 |
| zpaqstd-history.tar | OSREP `-m5` | 71.781.062 | 24.306.000 | 5,26 | 642 | 6,06 | 53 |
| zpaqstd-history.tar | SREP 4.01 `-m3f` | 37.944.396 | 5.447.448 | 0,49 | 33 | 0,37 | 56 |
| zpaqstd-history.tar | SREP 4.01 `-m5f` | 34.099.680 | 5.436.944 | 0,79 | 36 | 0,35 | 57 |
| zpaqstd-history.tar | Omega 3.0.0 `-m3` | 37.850.722 | 5.448.024 | 1,55 | 34 | 0,56 | 119 |
| zpaqstd-history.tar | Omega 3.0.0 `-m5` | 33.988.901 | 5.435.456 | 1,92 | 36 | 0,55 | 119 |

- **`-m6` da el menor tamaño final de los tres programas en los cuatro
  archivos**, por poco: hasta 0,8 % menos que SREP y Omega. Frente a
  `xz` sin preprocesar gana entre 0,08 % y 1,2 %. Con más repeticiones lejanas
  la diferencia crece (`scoreboard.md`).
- **`-m3` y `-m5` dejan la salida más chica, pero empeoran mucho lo que da
  `xz`.** Solo sirven sin compresor detrás.
- **SREP comprime más rápido en los cuatro**, y con 4 a 7 veces menos CPU:
  `-m6` reparte su trabajo entre varios hilos. Omega es más lento que `-m6`.
- **Memoria:** `-m6` usa lo mismo que SREP en versions y zpaqstd-history, y más
  en silesia (43 contra 31 MB) y real64 (72 contra 21 MB).
- **Descomprimir:** SREP y `-m6` están cerca.
- Estos tiempos no se comparan con los de abajo, que son con turbo.

## `-m7`: repeticiones con cambios (2026-12-24, borrador v8)

30 conjuntos, 4,7 GB, un proceso de cuatro hilos por medida, con el servidor
cargado: los tiempos son aproximados. Tamaño final frente a `-m6`:

| datos | MB | xz -9 | zstd -19 --long=27 | xz, `-l64` |
|---|---|---|---|---|
| firmware de Raspberry Pi, 6 versiones | 134 | −41,81 % | −42,23 % | −42,71 % |
| WebKit, 2 versiones | 192 | −36,72 % | −23,21 % | −38,12 % |
| Chrome, 2 versiones | 373 | −23,56 % | −23,78 % | −27,93 % |
| Node, 2 versiones | 249 | −20,24 % | −10,92 % | −21,03 % |
| numpy, 4 versiones | 230 | −12,20 % | −13,31 % | −12,69 % |
| gh, 3 versiones | 150 | −11,82 % | −14,84 % | −13,15 % |
| uv para Windows, 3 versiones | 103 | −10,96 % | −15,34 % | −12,34 % |
| zpaq-std, 7 versiones | 117 | −10,91 % | −10,96 % | −12,40 % |
| .NET, 2 versiones | 156 | −2,12 % | −4,52 % | −2,96 % |
| silesia | 211 | −0,07 % | −0,15 % | −0,18 % |
| SQLite, dos estados | 80 | +0,03 % | −1,89 % | −0,03 % |
| archivos de juegos | 201 | +0,10 % | +0,06 % | +0,09 % |
| imágenes | 78 | +0,10 % | +0,08 % | +0,11 % |
| texto variado | 106 | +0,12 % | −0,10 % | +0,09 % |

| los 30 juntos | `-m6` | `-m7` | `-m7 -l64` |
|---|---|---|---|
| con xz -9, MB | 1374 | 1313 | 1306 |
| con zstd, MB | 1449 | 1391 | 1384 |
| comprimir, s | 39 | 78 | 97 |
| descomprimir, s | 14 | 16 | 16 |
| memoria máxima al comprimir, MB | 106 | 307 | 579 |
| memoria máxima al descomprimir, MB | 125 | 179 | 192 |

El peor de los 30 es el texto variado con xz. El archivo `.osr` de `-m7` puede ser mayor
que el de `-m6`: deja como literales lo que xz o zstd ya comprimen bien.

## `--for`: ajustes según el compresor de atrás (2026-12-24)

Tamaño final, con la ida y vuelta comprobada. `xz -9 -T1`,
`zstd -19 --long=27 --single-thread` y `zpaq -m1`. gh y .NET no se usaron para
elegir los valores.

| datos | xz: `-m6` | xz: `--for=xz` | | zpaq: `-m6` | zpaq: `--for=zpaq` | |
|---|---:|---:|---:|---:|---:|---:|
| chrome, 2 versiones | 103.255.520 | 87.820.656 | -14,9 % | 152.124.941 | 118.664.300 | -22,0 % |
| node, 2 versiones | 39.567.232 | 34.419.596 | -13,0 % | 62.387.821 | 51.966.890 | -16,7 % |
| zpaq-std, varias versiones | 10.356.724 | 10.371.868 | +0,15 % | 21.419.567 | 16.271.331 | -24,0 % |
| gh, 3 versiones | 11.767.028 | 11.767.528 | 0,0 % | 30.413.175 | 18.834.698 | -38,1 % |
| .NET, 2 versiones | 25.724.776 | 25.727.356 | 0,0 % | 41.799.802 | 38.740.160 | -7,3 % |
| versions.tar | 4.681.952 | 4.688.496 | +0,14 % | 6.906.933 | 6.762.604 | -2,1 % |
| silesia.tar | 48.707.612 | 48.729.400 | +0,04 % | 69.497.214 | 68.829.454 | -1,0 % |
| game-assets.tar | 301.083.756 | 301.067.900 | 0,0 % | 340.225.540 | 338.181.190 | -0,6 % |
| enwik8 | 24.863.544 | 24.890.352 | +0,11 % | | | |

Con zstd: chrome 111.276.443 → 90.515.884 (-18,7 %); node, gh y .NET, sin
cambio.

- **`--for=xz` y `--for=zstd` solo ayudan si los datos se repiten más lejos que
  el diccionario.** gh y .NET ocupan unos 150 MB, y sus versiones quedan al
  alcance de xz.
- **`--for=zpaq` gana en los ocho archivos medidos.**
- **Costo en chrome (373 MB):** `-m6`, 8 s de CPU y 114 MB; `--for=xz -l128`, 12 s
  y 234 MB (96.915.608 bytes, -6,1 %); `--for=xz`, unos 20 s y 840 MB;
  `--for=zpaq`, 17 s y 427 MB.

# Línea base histórica (2026-11-10)

> **Mediciones históricas: 2026-11-10/11, OSREP 0.0.2 a 0.0.14, antes de
> `-m6`.** No describen el default actual: desde 0.0.15 es `-m6` (formato
> v7). Aquí "default" es el de entonces, `-m3`. Nada se volvió a medir con
> 0.1.1. Los números de `-m6`, con su fecha, están en `docs/scoreboard.md`,
> `docs/release-0.0.18.md` y `docs/release-0.1.1.md`.

**Fecha: 2026-11-10.** Primera línea base del proyecto. Nada de esto es una
promesa: son los números de ese día y el punto de partida.

## Máquina y binarios

- CPU: Intel Xeon E5-2697A v4 @ 2.60 GHz, x86-64 (64 hilos visibles).
- OSREP 0.0.14, compilado con FPC 3.2.2 `-O2` y el CDC/match/CRC nativos, con
  codificación paralela de bloques (`-tN`, default automático hasta 8).
- SREP 3.92 beta (2013-07-23), binario `srep64` de
  `repo-extras/srep392.zip`. No hay binario de 3.93a en el árbol; 3.92 es
  la referencia publicada más cercana.
- Omega SREP 3.0.0, binario `osrep-linux-x86_64` de `release-3.0.0`.
- Entrada: `real64.bin`, 64 MiB de datos reales del bench de r240.
- Tiempos de pared, una corrida; el ruido de la máquina es de decenas de ms.

## Resultados

| herramienta | ajustes | salida (bytes) | ratio | tiempo |
|---|---|---:|---:|---:|
| OSREP | `-m3` (default: `-l4 -c1 -a16`, `-t` auto) | 39.551.315 | 58,94 % | 1,23 s |
| OSREP | `-m4` (default, `-t` auto) | 38.353.352 | 57,15 % | 1,53 s |
| OSREP | `-m5` (default, `-t` auto) | 38.083.480 | 56,75 % | 1,51 s |
| OSREP | `-m3 -t1` | 39.551.315 | 58,94 % | 4,8 s |
| OSREP | `-m3 -l64 -c64` (`-t` auto) | 51.278.520 | 76,41 % | 0,92 s |
| OSREP | `-m4 -l64 -c64` (`-t` auto) | 51.249.808 | 76,37 % | 1,02 s |
| OSREP | `-m5 -l64 -c64` (`-t` auto) | 51.155.786 | 76,23 % | 1,42 s |
| OSREP | `-m3 -l128 -c128` (`-t` auto) | 54.107.363 | 80,63 % | 0,94 s |
| SREP 3.92 | `-m3` (default: `-l512 -c512 -a4/4`) | 58.333.128 | 86,92 % | 0,24 s |
| SREP 3.92 | `-m3 -l64 -c64` | 51.925.720 | 77,38 % | 0,35 s |
| SREP 3.92 | `-m4 -l64 -c64` | 50.535.519 | 75,30 % | 0,32 s |
| SREP 3.92 | `-m5 -l64 -c64` | 50.535.519 | 75,30 % | 0,34 s |
| Omega 3.0.0 | `-m3` | 58.291.120 | 86,86 % | 0,49 s |
| Omega 3.0.0 | `-m3 -l64 -c64` | 51.181.908 | 76,27 % | 0,80 s |
| Omega 3.0.0 | `-m4 -l64 -c64` | 49.814.847 | 74,23 % | 0,64 s |
| Omega 3.0.0 | `-m5 -l64 -c64` | 49.814.847 | 74,23 % | 0,68 s |

En `text.bin` y `mixed.bin` pasa algo parecido: OSREP gana en su default
porque busca matches desde 4 bytes, pero a igualdad de `-l64 -c64` queda
entre Omega `-m3` y `-m4`, y muy por detrás en tiempo.

## Lectura

1. **Comparar defaults no es justo.** OSREP usa `-l4 -c1`; SREP y Omega usan
   `-l512 -c512` para archivos enormes. El ratio de OSREP en default es
   mucho mejor (39,6 MB contra 58,3 MB), pero su default hace mucho más
   trabajo.
2. **La codificación paralela cambió el Pareto.** El default `-m3` bajó de
   4,8 s (`-t1`) a 1,23 s (auto, 8 hilos) sin cambiar un byte del archivo.
   `-m4`/`-m5` bajan el stream a 38,1 MB (56,75 %) en ~1,5 s: el mejor ratio
   de la tabla, a cambio de ~2,4× el tiempo de Omega `-m4`.
3. **A igualdad de ajustes, Omega `-m4`/`-m5` gana:** 49,8 MB contra
   51,2 MB de OSREP `-m5`, y 0,64 s contra 1,42 s. SREP `-m4` es aún más
   rápido (0,32 s) con 50,5 MB. OSREP `-m5` sí gana en el default
   (38,1 MB contra 49,8 MB).
4. **El hueco que queda** es el match finder a igualdad de `-l/-c`: C/asm o
   un parseo más inteligente, no otro método nominal.
5. **El objetivo medible** es un Pareto: a igual ratio que Omega `-m4`,
   tiempos comparables, y a igual tiempo, mejor ratio. Hoy el default de
   OSREP es un punto fuerte en ratio, pero falta el método que compita en
   ratio con `-m4`/`-m5` a la misma velocidad.

## Reproducir

```sh
# OSREP
# (hoy los objetos de src/c van antes, y -Fo dice dónde están)
mkdir -p build/o build/u
for c in cdc match lr vhash_nh crc_native; do
  cc -O3 -fno-builtin -fno-stack-protector -c src/c/osrep_$c.c -o build/o/osrep_$c.o
done
fpc -Mobjfpc -O2 -Sh -Fu./src/pascal -Fo./build/o -FU./build/u -FE./build src/pascal/osrep.lpr

# con los binarios de referencia
python3 scripts/bench_vs_srep.py \
  --osrep build/osrep \
  --srep /ruta/a/srep64 \
  --omega /ruta/a/osrep-linux-x86_64 \
  --input /ruta/a/real64.bin
```

## Próximos pasos (lista del 2026-11-10; lo vigente está en `ROADMAP.md`)

1. **Match finder más rápido**: llevar el lazo a C/asm o rediseñarlo para
   no recorrer cada byte cuando `-c > 1`; medir cada cambio. La
   paralelización ya está; el límite ahora es el trabajo por bloque.
2. **`-m4`/`-m5`**: parseo perezoso/óptimo y búsqueda más profunda, con la
   meta de bajar de 49,8 MB en `real64.bin` sin perder el orden de magnitud
   de tiempo.
3. **`-dup` de escritura** y dedup por contenido (la otra mitad de la meta).
4. Repetir esta tabla en cada release; los números viejos no se borran.

## Dedup (`-dup`)

Entrada sintética `twice64.bin`: `real64.bin` (64 MiB) concatenado consigo
mismo, 128 MiB. El cuerpo deduplicado de OSREP es 67.145.683 bytes (casi una
copia); el archivo final es el cuerpo comprimido con `-m3`.

| herramienta | ajustes | archivo | tiempo |
|---|---|---:|---:|
| OSREP | `-dup -m3` (auto) | 39.558.390 | 2,46 s |
| Omega 3.0.0 | `-dup -m3` | 58.397.529 | 1,03 s |
| OSREP | `-dup -m3`, `zeros.bin` 256 KiB | 182 | 0,01 s |
| Omega 3.0.0 | `-dup -m3`, `zeros.bin` 256 KiB | 1.449 | 0,01 s |

OSREP gana tamaño en los dos casos y pierde tiempo en el grande; el CDC y la
tabla de chunks son Pascal todavía. Falta el corpus multi-versión real para
comparar con zpaq-std/zpaqfranz, que es el siguiente paso de dedup.

## Dedup multi-versión (`versions.bin`)

Cuatro versiones de `real64.bin` (67 MiB cada una, 268 MiB en total), con
cambios pequeños y distintos por versión. `zpaq-std v2.7.0` archivó el
directorio; OSREP deduplicó la concatenación (`versions.bin`).

| flujo | archivo | tiempo |
|---|---:|---:|
| zpaq-std `-m1` | 42.516.733 | 0,89 s |
| zpaq-std `-m5` | 36.018.487 | 215 s |
| OSREP `-m1` (dedup stored, 8 KiB) | 75.320.943 | ~2,2 s |
| OSREP `-m2` (dedup stored) | 76.319.202 | 2,08 s |
| OSREP `-dup -m5` | 41.355.999 | 3,80 s |
| OSREP `-dup -m5`, después zpaq-std `-m1` | 41.177.567 | +0,60 s |

Lectura: OSREP `-m1`/`-m2` encuentran los duplicados y el cuerpo único queda
en ~76 MB; el LZ de `-dup -m5` baja el archivo a 41,36 MB. Contra zpaq `-m1`
(42,52 MB, 0,89 s), OSREP + zpaq `-m1` es un poco más chico (41,18 MB) pero
más lento. Contra zpaq `-m5` (36,02 MB), OSREP queda 14 % más grande, pero
tarda ~50× menos. No es una comparación de compresores equivalentes: OSREP
es el preprocesador; la comparación limpia con el deduplicador de zpaq
requiere el mismo backend y el mismo nivel, que es el siguiente paso.

## CDC nativo (C) vs referencia Pascal

`twice64.bin` (128 MiB), mismo binario, `-dOSREP_NO_NATIVE` para forzar la
referencia:

| modo | Pascal | C |
|---|---:|---:|
| `-m1` | 1,17 s | 0,83 s |
| `-m2` | 1,33 s | 1,10 s |
| `-dup` (incluye LZ) | 2,42 s | 2,37 s |

Los archivos son byte-idénticos; `tests/native_cdc.sh` es la compuerta. El
`-dup` apenas cambia porque el LZ domina el tiempo.

## Match finder nativo (C) vs referencia Pascal

`real64.bin`, mismos bytes de salida:

| modo | Pascal | C | salida |
|---|---:|---:|---:|
| `-m3` | 1,33 s | 1,03 s | 39.551.315 |
| `-m4` | 1,43 s | 1,16 s | 38.353.352 |
| `-m5` | 1,53 s | 1,14 s | 38.083.480 |

Para `-m4`/`-m5` con `-l >= 8` el match finder usa un hash de 8 bytes, y con
`-l >= 16` uno de 16 (nunca `-m3`, que conserva el fixture `-m3 -l64`):

| flujo | antes (hash4, Pascal) | ahora (hash16, C) |
|---|---:|---:|
| `-m4 -l64 -c64` | 51.249.808 / 1,02 s | 51.029.246 / 0,94 s |
| `-m5 -l64 -c64` | 51.155.786 / 1,42 s | 51.001.239 / 0,93 s |
| `-m5 -l64 -c64 -a32` | 51.082.852 / 1,75 s | 50.983.721 / ~1,0 s |

`-c` no significa lo mismo en los tres: en SREP/Omega es **L**, el largo de
chunk del diccionario (`-c; 0 = derivado de MinMatch` en el código legacy),
mientras que en OSREP es el **stride de inserción** de la cadena. Por eso
`-l64 -c64` no es una comparación equivalente. El punto comparable con Omega
`-l64 -c64` es OSREP `-l64 -c8 -a32`: 49.811.892 contra 49.814.847 (OSREP
gana por ~3 KB), a ~1,1 s contra 0,60 s de Omega. A igual tiempo, el default
`-m5` de OSREP gana por ~15 puntos de ratio.

`tests/native_match.sh` es la compuerta (byte a byte, también con
`-l64 -c64 -a32` y entrada vacía). Para `-l >= 32` el hash es de 32 bytes.

Con `-l64 -c8 -a32`, OSREP da **49.811.892** y Omega `-m4` 49.814.847:
OSREP gana por ~3 KB, pero tarda ~1,14 s contra 0,64 s. A igual `-c64`
Omega sigue ganando ratio/tiempo (49,8 vs 51,0 MB, 0,64 vs 0,93 s). El
default `-m5` sigue ~1,8× más lento que Omega `-m4`, pero con 15 puntos
menos de ratio.

## CRC-32C nativo

`real64.osr` (38 MB, `-m5`): `--verify` con la tabla Pascal 0,116 s; con
SSE4.2 0,029 s (~4×). El encode `-m3` baja de ~1,43 s a ~1,04 s, aunque ahí
también influye el match finder nativo. Los bytes son los mismos.

### El parámetro `-c` y el ratio

`-m5 -l64 -a32` en `real64.bin`, variando `-c` (posición de inserción del
hash chain):

| `-c` | salida | tiempo |
|---|---:|---:|
| 1 | 49.584.278 | 2,55 s |
| 4 | 49.758.002 | 1,25 s |
| 16 | 50.113.181 | 1,05 s |
| 64 | 51.005.877 | 0,93 s |

Con `-c1`/`-c4` OSREP ya baja de los 49,81 MB de Omega `-m4`, pero a más
tiempo; con `-c64` Omega gana ratio y tiempo. La diferencia no es solo el
hash: `-c` controla cuántas posiciones entran a la cadena, y el `-c` de SREP
no tiene exactamente la misma semántica. El default de OSREP (`-m5`, `-c1`)
sigue siendo el mejor ratio de la tabla, a ~1,14 s.

## Corpus real multi-versión vs zpaq

Cuatro snapshots reales del árbol de `zpaq-std` (commits `9589ee8`,
`7539f76`, `5548dea`, `3ca8cd6`), empaquetados en un `tar` de **125 MB**.
El backend final es el mismo en todos los casos: `zpaq-std -m1` (sin contar
el tiempo de `tar`).

| flujo | archivo final | tiempo total |
|---|---:|---:|
| zpaq-std `-m1` sobre el tar | 15.293.540 | 0,74 s |
| OSREP `-m1` (fixed-window, 8 KiB) + zpaq `-m1` | **8.873.745** | ~1,51 s |
| OSREP `-m2` (order-1 CDC) + zpaq `-m1` | 15.300.762 | 2,06 s |
| OSREP `-dup -m5` + zpaq `-m1` | 21.940.622 | 3,43 s |

Lectura:

- El **`-m1` fijo** de OSREP deja un cuerpo que zpaq comprime un **42 % más
  chico** que su propio dedup+compresión, a ~2× el tiempo. El default de
  `-m1` es un promedio de 8 KiB (el de SREP m1); con 4 KiB baja a 8,53 MB,
  pero sube el overhead de meta.
- El **`-m2` orden-1** queda empatado con zpaq: no sorprende, es el mismo
  tipo de CDC que usa zpaq.
- Pasar `-dup -m5` antes de zpaq **empeora** el resultado: el LZ de OSREP
  destruye la estructura que el dedup de zpaq aprovecha. Para un backend
  zpaq conviene `-m1`, no `-dup -m5`.
- Esto es una comparación con el **mismo backend**; no mezcla el compresor
  de zpaq con el preprocesador de OSREP.

`tests`/scripts de esta medición: snapshots con `git archive`, `tar`, y las
dos pipelines; los números son reproducibles con los mismos commits y el
mismo `zpaq-std v2.7.0`.

### Segundo corpus: PJA

Cinco snapshots de `pja` (`git archive` de cinco commits), tar de **33,6 MB**.
Mismo backend `zpaq-std -m1`:

| flujo | archivo final | tiempo total |
|---|---:|---:|
| zpaq-std `-m1` sobre el tar | 2.817.606 | 0,50 s |
| OSREP `-m1` (8 KiB) + zpaq `-m1` | **1.732.628** | 0,66 s |

Otra vez ~38 % más chico con el dedup fijo de OSREP, a 1,3× el tiempo. El
default de 8 KiB no está sobreajustado a un solo árbol.

### AVX2 en `match_len` (descartado)

Se probó una ruta AVX2 (32 bytes por iteración) con dispatch por CPUID para
la comparación de longitud de match. En `real64.bin` no mejoró: `-m3`
~1,12→1,14 s y `-m5` ~1,21→1,24 s (medianas de 3 corridas). La mayoría de
los candidatos fallan en los primeros 8 bytes, así que el costo de la ruta
AVX2 no se compensa. Se revirtió; queda la comparación de 8 bytes.


## Presupuesto de memoria (`-mem`, 0.0.12)

`real64.bin`, `-m5`, Linux x86_64. `-mem` elige el bloque para 8 hilos, así
que el archivo no depende de `-t`. RSS pico con `wait4`.

| ajustes | bloque | salida | ratio | tiempo | RSS |
|---|---:|---:|---:|---:|---:|
| default | 8 MiB | 38.083.480 | 56,75 % | 1,14 s | 656 MB |
| `-mem512` | 4 MiB | 38.057.780 | 56,71 % | 1,15 s | 329 MB |
| `-mem192` | 2 MiB | 38.336.931 | 57,13 % | 1,17 s | 164 MB |
| `-mem128` | 1 MiB | 38.619.776 | 57,55 % | 1,40 s | 84 MB |
| `-mem64` | 512 KiB | 39.102.508 | 58,27 % | 1,81 s | 45 MB |
| `-mem24` | 256 KiB | 40.960.436 | 61,05 % | 6,58 s | 22 MB |
| `-mem128 -t1` | 1 MiB | 38.619.776 | 57,55 % | 4,04 s | 15 MB |

Lectura:

- **128 MB** es el punto dulce: 84 MB reales y +1,4 % de ratio (+0,54 MB).
- **192–256 MB** dan 164 MB reales y +0,7 % (+0,25 MB).
- 64 MB y menos empiezan a costar ratio y tiempo; 24 MB solo para máquinas
  muy chicas.
- `-t1` con `-mem128` da el mismo archivo (1 MiB de bloque) y baja a 15 MB,
  a cambio de 4 s.
- El decoder no cambiaba en 0.0.12: reconstruía toda la salida (210 MB).
  Desde 0.0.13 no (sección siguiente).


## Decode: memoria y tiempo

`real64.bin`, 64 MiB, archivo `-m5` (8 bloques de 8 MiB), Linux x86_64.
RSS pico con `wait4`.

| versión | flujo | salida | tiempo | RSS |
|---|---|---:|---:|---:|
| 0.0.12 | `-d` (global) | 67.108.864 | 1,45 s | 210 MB |
| 0.0.13 | `-d` por bloques | 67.108.864 | 1,10 s | 42 MB |
| **0.0.14** | `-d` por bloques | 67.108.864 | 1,10 s | **42 MB** |
| 0.0.12 | `-d` de `-dup -m5` | 67.108.864 | 11,9 s | 3.225 MB |
| 0.0.13 | `-d` de `-dup -m5` | 67.108.864 | 1,10 s | 106 MB |
| **0.0.14** | `-d` de `-dup -m5` (body en archivo temporal) | 67.108.864 | 1,16 s | **42 MB** |
| 0.0.12 | `-d` cross-block sintético 64 MiB | 67.108.864 | 0,41 s | 74 MB |
| **0.0.14** | `-d` cross-block sintético 64 MiB | 67.108.864 | **0,09 s** | **5 MB** |

- El decoder por bloques aplica cuando todos los matches caen dentro de su
  bloque (lo que escribe OSREP). Si alguno cruza, el decoder streaming
  produce la salida en orden de posición con una ventana deslizante; el
  fixture `text-b1mb-m3.osr` y el sintético `tests/gen_crossblock.py` lo
  cubren.
- El `-dup` ahora referencia los chunks únicos del body por offset, preasigna
  la salida y la escribe en streaming; antes copiaba cada chunk y crecía el
  buffer de salida de a un chunk (O(n²)).
- `--verify` no cambia: solo valida CRC y contenedor.
- Es el decoder de v6. El de v7 (`-m6`) está en `spec/format-v7.md`.
