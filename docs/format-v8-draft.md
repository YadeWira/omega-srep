# Formato v8: borrador para aprobar (2026-12-24)

**Este documento quedó como historia.** Lo que se implementó está en
`spec/format-v8.md` (congelado en la 1.3.0, `-m7`): coincidencias aproximadas y
extensiones, sin filtros ni la tabla al final.

**No es normativo.** v6 y v7 siguen congelados y
todos los lectores los seguirán leyendo. Las cifras son de prototipos, medidas
dos veces por agentes distintos salvo donde se dice.

## Qué agrega sobre v7

1. **Coincidencias aproximadas.** Una coincidencia puede tener parches: bytes
   que no son iguales al origen. Es la razón de hacer un formato nuevo.
2. **Secciones de extensión**, para agregar cosas sin pasar a un v9.
3. **Filtros opcionales de código** (x86 y ARM64) sobre los literales.
4. **La tabla puede ir después de los bloques.** El encoder escribe en una
   pasada, sin volver atrás. (Medido por un solo agente.)

El digest, los CRC, los varints y el pie son los de v7.

## Estructura propuesta

```
header      como v7, con magic "OSR8", versión 8 y flags
seed        como v7
secciones   type u16, flags u16 (bit 0 = crítica), size u64, datos, crc u32
bloque 1..N literales + parches del bloque + digest + CRC
tabla       gap, length, distance (como v7); antes o después de los bloques
pie         como v7, con la posición de la tabla
```

- Una sección crítica desconocida hace que el lector rechace el archivo y diga
  que lo escribió un OSREP más nuevo. Las demás se ignoran.
- Un archivo sin parches ni filtros equivale a uno v7.

## Parches

Dentro de una coincidencia, los bytes se copian del origen. Una columna `skip`
dice cuántos bytes copiar hasta el próximo parche. Cada parche son 4 bytes
little-endian que se suman a los 4 del origen (menos al final de la
coincidencia o si la distancia es menor que 4). Las direcciones que cambian
entre dos compilaciones suelen cambiar en la misma cantidad, así que el
compresor de atrás comprime bien esas sumas.

En el prototipo las columnas son globales. La propuesta es guardarlas por
bloque, para no tenerlas todas en memoria. **Lo que cuesta en tamaño no está
medido.**

## Control automático

Sin control, los parches empeoran los datos sin versiones repetidas (silesia
+1,32 % con xz). El encoder compara, en cada región, lo que costarían los
parches y lo que costarían los literales, y usa lo más barato. Con eso silesia
queda en -0,46 % y el peor caso medido es +0,30 %. El prototipo estima con
libzstd; OSREP necesita un estimador propio.

## Resultados verificados (parches con control, frente a -m6)

| datos | xz | zstd |
|---|---|---|
| varias versiones de un programa | -3 % a -15 % | -6 % a -17 % |
| silesia | -0,46 % | sin resumir |
| peor caso (TIFF/PSD) | +0,30 % | +0,26 % |

Filtros de código: silesia -2,2 % con xz y -3,4 % con zstd, pero hasta +16,2 %
en una mezcla de imágenes con la selección actual. Por eso irían apagados por
defecto y solo para código.

### Lo que ya se consigue sin formato nuevo

El estudio de elección de coincidencias (2026-12-24, un solo agente) encontró
que una **búsqueda en dos niveles** da parte de la ganancia escribiendo v7:
largo mínimo 512 cerca, y 32 más allá de la ventana del compresor de atrás.
Tamaños finales con `xz -9` (diccionario de 64 MiB):

| datos | `-m6` | dos niveles (v7) | parches con control (v8) |
|---|---:|---:|---:|
| node, 2 versiones | 39.564.112 | 34.465.792 (-12,9 %) | 30.962.968 (-21,7 %) |
| chrome, 2 versiones | 103.278.344 | 88.245.756 (-14,6 %) | 73.597.164 (-28,7 %) |
| silesia | 48.715.840 | 48.702.640 (-0,03 %) | -0,46 % |

Si `xz` tiene un diccionario que abarca todo el archivo, los parches dan menos:
-6,4 % en node y -8,2 % en chrome, frente a la mejor alternativa.

Los dos niveles ya están hechos: `--for=xz` y `--for=zstd` (mediciones en
`docs/benchmarks.md`). Wira decidió el 2026-12-24 dejar el v8 para una 1.x.

## Costo

- Comprimir: entre 3,4 y 6,5 veces la CPU de `-m6`, y unos 470 MB en el
  prototipo.
- Descomprimir: CPU parecida a la de v7, y unos 360-396 MB en el prototipo, que
  no trabaja por partes.

Por eso sería un **método nuevo (`-m7`)**. `-m6` sigue siendo el default y
sigue escribiendo v7.

## Antes de congelarlo

1. Prototipo que descomprima por partes, con memoria parecida a la de `-m6`.
2. Estimador propio para el control, sin libzstd.
3. Medir parches por bloque frente a columnas globales.
4. Fuzzer, archivos de referencia y prueba en Windows, x86 y ARM64.

Si 1 o 2 no salen bien, 1.0.0 puede publicarse con v6 y v7, y v8 llegar en una
1.x.

## Descartado

- Filtrar el archivo antes de buscar repeticiones.
- Un digest más barato en lugar de VHASH.
- Filtros delta para audio e imágenes, hasta tener un detector que no empeore
  la mezcla de imágenes.
