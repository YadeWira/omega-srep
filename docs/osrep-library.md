# OSREP como librería para proyectos externos

**Estado: OSREP 1.3.2, revisado el 2026-12-26.** Las secciones 2, 2.1, 3 y
4.0 describen lo que hay; lo marcado como plan es del 2026-11-10 y no está
hecho. La ABI es **estable desde la 1.0.0** para toda la serie 1.x: las
funciones, los códigos de error y la forma de `osrep_options` no cambian; solo se
agrega (README, *Stability*).

La librería y el CLI comparten el encoder y el decoder. El CLI entero está
también dentro de la librería, como `osrep_run`. Los archivos son
`include/osrep.h`, `src/lib/osrep_lib.pas`, `src/lib/osrep7z.c` (el plugin de
7-Zip), `src/lib/build.sh`, `src/lib/test_lib.c`, `tests/lib.sh`,
`tests/lib_run.sh` y `tests/lib_7z.sh`.

El plan de integración toma a **PJA, PMPA, PRA, PPA y PAIA** como primeros
consumidores. PJA (`libpja`) es el modelo, por veterano y por compartir
FPC + C y licencia MIT. Los proyectos
`pack*` **no son la familia**: son sus predecesores ("Successor of" en las
tablas de la familia) y solo aparecen aquí como historia de la API.

## 0. Por qué

OSREP es un preprocesador/dedup, no un compresor final. Los proyectos que
pueden aprovecharlo ya existen y tienen interfaces parecidas:

La familia actual, según la tabla "Sibling | Formats | Successor of" de
PJA, PMPA, PRA, PPA y PAIA:

| proyecto | formatos | Successor of | licencia | artefacto hoy |
|---|---|---|---|---|
| **PJA** | JPEG, JPEG-LS, JPEG 2000 | packJPG | MIT | `libpja`: `pja.so`/`.dll`/`.dylib`, `pja.h`, `test_lib.c`, plugin 7-Zip y codecs zpaq-std |
| **PMPA** | MPEG audio (MP1, MP2, MP3) | packMP3, packMP2 | MIT | CLI; todavía sin librería propia; vendoriza PJA |
| **PRA** | raster (PNM, BMP, TIFF, PSD, HDR, ...) | packPNM | MIT | CLI; todavía sin librería propia |
| **PPA** | familia PNG (PNG, APNG, MNG, JNG) | packPNG | MIT | `libppa`: `ppa.so`/`.dll`/`.dylib`, `ppa.h`, plugin 7-Zip |
| **PAIA** | imágenes animadas (GIF, WebP, FLI/FLC, ANI, IFF ANIM) | (nuevo) | MIT | plugin de zpaq-std (`paia.so`); sin librería C general todavía |

Fuera de la familia, pero relevantes:

| proyecto | papel | licencia |
|---|---|---|
| **zpaq-std** | archivador; dedup por fragmentos (ver `docs/zpaq-dedup-study.md`) | MIT |
| **packJPG** | predecesor de PJA | LGPL-3.0 |
| **packMP3**, **packMP2** | predecesores de PMPA | LGPL-3.0 |
| **packPNG** | predecesor de PPA | MIT |
| **packPNM** | predecesor de PRA | LGPL-3.0 |

PJA es el mejor modelo para OSREP: mismo lenguaje (Free Pascal + C + asm),
misma licencia, y ya tiene `libpja` con `pja.h`, `test_lib.c`, filtro y
plugin. PPA confirma que el patrón se repite (`libppa`, `ppa.h`). PMPA, PRA y
PAIA son consumidores naturales, aunque sus librerías aún no existan. Los
`pack*` no se integran: son los predecesores que la familia reemplaza.

## 1. Principios (2026-11-10)

1. **El núcleo no depende del CLI.** El parser de opciones, los textos y el
   progreso quedan en el cliente; la librería recibe opciones tipadas.
2. **ABI C estable.** `extern "C"`, `cdecl` (`OSREP_CALL` en Win32), tipos de
   ancho fijo, ningún `AnsiString`/objeto Pascal cruzando la frontera.
3. **Sin estado global.** Cada llamada recibe su contexto/opciones; el error
   es thread-local. Se puede llamar desde varios hilos a la vez.
4. **Memoria del llamador o de la librería, explícita.** Las funciones que
   devuelven buffers usan `osrep_free`. (Plan, sin hacer:
   `osrep_compress_bound`/`osrep_compress_into` para el buffer del llamador.)
5. **Ninguna excepción escapa.** Cada export atrapa y devuelve un código de
   error; el detalle queda en `osrep_last_error()` (thread-local).
6. **El formato no cambia.** La librería usa los formatos de `spec/`; no
   introduce un contenedor nuevo.
7. **MIT.** La librería es MIT, igual que PJA, PMPA, PRA, PPA, PAIA y
   zpaq-std, así que con la familia no hay fricción de licencia. Los
   predecesores `pack*` son LGPL-3.0 (salvo packPNG, MIT); solo importan si
   alguna vez se usan como host, y ahí el linkeo dinámico es lo simple.

## 2. API de L0 (`osrep.h`)

El header normativo es `include/osrep.h`; esto es lo que exporta la librería
en 1.0.0, además de `osrep_run` (§2.1) y las seis funciones de 7-Zip.

**Formatos:** `osrep_compress*` escribe v6 con los métodos 1 a 5 y v7 con el
6, el default de la CLI (desde la API 3, en 0.2.0). El método 7 (API 4, desde
1.1.0) escribe v8, congelado desde la 1.3.0. `osrep_decompress*` lee los tres.

Con el método 7 pon `block_size` en 0: así usa 32 MiB, y
`osrep_options_default()` deja 8 MiB. No combina con `dedup` ni con `backend`.

```c
#define OSREP_API_VERSION 5   /* 2: osrep_run(); 3: método 6, align, backend,
                                 osrep_api_version(); 4: método 7;
                                 5: max_distance_mb */

enum {
    OSREP_OK = 0,
    OSREP_E_DATA = 1,        /* dañado, truncado o no es OSR6, OSR7 ni OSR8 */
    OSREP_E_MEMORY = 2,      /* sin memoria, o sobre max_output */
    OSREP_E_IO = 3,          /* falló una lectura/escritura */
    OSREP_E_ARG = 4,         /* puntero nulo u opción inválida */
    OSREP_E_VERSION = 5,     /* escrito por un OSREP más nuevo */
    OSREP_E_NOT_TAKEN = 6,   /* reservado: OSREP toma cualquier byte */
    OSREP_E_UNSUPPORTED = 7  /* opción, método o digest no
                                implementado */
};

typedef struct osrep_options {
    uint32_t struct_size;   /* sizeof(osrep_options), o 0 */
    int32_t  method;        /* 0 = default (-m3), 1..7 = -m1..-m7 */
    int32_t  format;        /* 0 = el del método: v7 con 6, v8 con 7, v6 con
                               el resto */
    int32_t  dedup;         /* 0 = off, 1 = -dup */
    int32_t  threads;       /* hilos del encoder: 0 = uno por CPU, hasta 8;
                               osrep_options_default pone 1 */
    uint64_t seed;          /* 0 = default determinista; si no, esa semilla */
    uint64_t block_size;    /* 0 = 8 MiB; 32 MiB con el método 7 */
    uint64_t max_output;    /* descompresión: 0 = sin tope extra */
    int32_t  min_match;     /* 0 = 4; método 6: menos de 32 (también el
                               default, 4) es 512; método 7: igual, 128 */
    int32_t  chain_depth;   /* 0 = 16 */
    int32_t  stride;        /* 0 = 1 */
    int32_t  digest;        /* -1 = default, 0 = ninguno (-hash-),
                               1 = VHASH-128 */
    int32_t  align;         /* métodos 6 y 7: 0 = 16, hasta 4096 (API 3; antes
                               era reserved[0]) */
    int32_t  backend;       /* método 6 (--for): 0 = ninguno, 1 = xz, 2 = zstd,
                               3 = zpaq (OSREP_BACKEND_*) */
    uint32_t window_mb;     /* --window, en MiB, con xz y zstd: 0 = 64 y 128 */
    uint32_t max_distance_mb; /* métodos 6 y 7 (--max-distance), en MiB:
                               0 = sin límite (API 5; antes era reserved[0]) */
    uint32_t reserved[4];   /* debe ir en cero */
} osrep_options;

void OSREP_CALL osrep_options_default(osrep_options *o);
const char *OSREP_CALL osrep_version(void);       /* "OSREP 1.3.2" */
int OSREP_CALL osrep_api_version(void);           /* desde la API 3 */
const char *OSREP_CALL osrep_last_error(void);    /* thread-local */

int OSREP_CALL osrep_compress(const void *in, size_t in_size,
                              void **out, size_t *out_size,
                              const osrep_options *o);
int OSREP_CALL osrep_decompress(const void *in, size_t in_size,
                                void **out, size_t *out_size,
                                const osrep_options *o);

int OSREP_CALL osrep_compress_file(const char *in_path, const char *out_path,
                                   const osrep_options *o);
int OSREP_CALL osrep_decompress_file(const char *in_path, const char *out_path,
                                     const osrep_options *o);
void OSREP_CALL osrep_free(void *p);
```

`osrep_options_default()` llena los valores de `osrep -m3`: bloques de
8 MiB, mínimo 4, cadena 16, stride 1, digest VHASH-128 y la semilla
determinista 0. La diferencia son los hilos: 1 aquí (también con `o` = NULL)
y automático en el CLI. El archivo es el mismo con cualquier número. **No** hay semilla aleatoria: `seed=0` es el default
determinista, y cualquier otro valor se expande con `SeedFromNumber`, igual
que `--seed=N` en el CLI. `max_output` se comprueba contra el `origsize` del
header antes de reservar la salida y, en un archivo `-dup`, también contra el
tamaño final mientras se reconstruye (el `origsize` de un `-dup` es el cuerpo
deduplicado, no la entrada restaurada). Con `backend`,
`min_match` es la coincidencia más corta (menos de 32 = la del backend).
`struct_size` puede ser 0 o el tamaño
actual; un tamaño distinto devuelve `OSREP_E_ARG`.

`osrep_compress_file`/`osrep_decompress_file` usan el mismo núcleo que las
funciones de memoria. Sin hacer (plan de L1): `osrep_compress_bound`,
`osrep_compress_into` y los filtros por callbacks
(`osrep_filter_encode`/`decode`).

**Límites:**

- Hasta 0.1.1, `osrep_compress` con 2 GiB o más, y `osrep_compress_file` con
  dedup o los métodos 1 y 2 desde ese tamaño, daban un archivo malo con
  `OSREP_OK`. Desde 0.1.2 funcionan.
- La misma ruta de entrada y de salida da `OSREP_E_IO` (desde 0.1.2).
- `osrep_compress_file` y `osrep_decompress_file` reemplazan una salida que ya
  existe solo cuando la nueva está completa; si fallan, no dejan nada a medias
  (desde la API 3).
- Los tamaños del archivo se comprueban antes de reservar memoria, pero un
  archivo válido y muy chico puede expandirse a varios GB: con datos que no son
  de confianza conviene poner `max_output`. No hay un límite de memoria como
  `-M`.
- Un formato futuro (`OSR9`) da `OSREP_E_VERSION`; un digest no implementado,
  `OSREP_E_UNSUPPORTED`.

### 2.0 Modo fragmentador/dedup (plan, no está en la librería)

La idea era exponer la etapa que zpaq-std necesita (ver
`docs/zpaq-dedup-study.md`). Al final se hizo aparte: `src/c/osrep_fragment.c`,
con su API en `docs/zpaq-fragment-api.md`, se integra por parche. El boceto
original:

```c
typedef struct osrep_frag {
    uint64_t off;        /* offset en el buffer de entrada */
    uint32_t size;
    uint8_t  sha1[20];
    uint32_t hits;       /* predictor de orden 1, para el data-type analysis */
    uint8_t  o1[256];
} osrep_frag;

typedef struct osrep_frag_params {
    int32_t  mode;       /* 0 = exacto zpaq, 1 = CDC de OSREP */
    int32_t  fragment;   /* log2, como -fragment de zpaq (6 = ~64 KiB) */
    uint32_t min, max;   /* 0 = derivados de fragment */
} osrep_frag_params;

int OSREP_CALL osrep_fragment_buffer(const void *buf, size_t len,
                                     const osrep_frag_params *p,
                                     osrep_frag **out, size_t *out_n);
void OSREP_CALL osrep_sha1(const void *buf, size_t len, uint8_t out[20]);
```

Serviría a cualquier host que quiera dedup por fragmentos sin adoptar el
contenedor `.osr`.

### 2.2 Compatibilidad con los predecesores pack (idea, sin hacer)

Los `pack*` no son la familia ni el objetivo de la integración. Si alguna vez
se usan como host (o se quiere comparar con su API), se puede ofrecer un
`osrep_compat.h` con la forma de 6 símbolos:

```c
void        osrep_init_streams(void *in_src, int in_type, int in_size,
                               void *out_dest, int out_type);
bool        osrep_convert_stream2stream(char *msg);
bool        osrep_convert_file2file(char *in, char *out, char *msg);
bool        osrep_convert_stream2mem(unsigned char **out, unsigned int *size, char *msg);
const char *osrep_version_info(void);
const char *osrep_short_name(void);
```

Sería una capa fina sobre la API de contexto; existe solo para esos hosts
históricos. La API recomendada sigue siendo la de §2, y la familia
(PJA/PMPA/PRA/PPA/PAIA) no la necesita.

### 2.1 La línea de comandos como función: `osrep_run` (0.0.19)

Para programas que ya llaman a SREP como librería (ytool con libsrep), la
misma forma que `srep_run`:

```c
int osrep_run(int argc, char **argv, intptr_t in_handle,
              intptr_t out_handle, intptr_t err_handle);
const char *osrep_version(void);   /* "OSREP 1.3.2" */
```

- `argv[0]` es el nombre del programa ("osrep") y el resto son los
  argumentos del CLI, en UTF-8. Los bytes que escribe son los del programa
  `osrep` con los mismos argumentos (`tests/lib_run.sh` los compara para
  cada método).
- "-" como entrada o salida es `in_handle`/`out_handle`; los mensajes van a
  `err_handle` (y `--version`, `--help` e `-i` a `out_handle`, como en el
  CLI). Descriptores POSIX o HANDLE de Windows. `-1` es el estándar del
  proceso y no se cierra; los demás se cierran antes de volver, cada uno una
  vez aunque se repita.
- Devuelve el código de salida del CLI (0, 2 línea de comandos, 3 E/S o
  memoria, 4 datos dañados) y nunca termina el proceso. Si falla, borra la
  salida que creó (no "-").
- Sin estado global: cada llamada libera lo que reservó y espera a los hilos
  que arrancó (`-m6 -tN`); varias llamadas pueden correr a la vez en hilos
  distintos. Un anfitrión que escribe a tuberías ignora SIGPIPE (una
  tubería sin lector es entonces un error de E/S, 3).
- stdin entra entero en memoria hasta 32 MiB y en un archivo temporal más
  allá (`--temp=DIR`, por defecto el del sistema), como en el CLI.

Para enlazarlo dentro de un programa Free Pascal sin DLL: la unidad
`src/pascal/osrep_cli.pas` (`OsrepRunArgs(Args, InH, OutH, ErrH,
CloseHandles)` con `string`s del propio programa, u `osrep_run` con la forma
C), con las unidades y objetos de `scripts/build_osrep_unit.sh`. El CLI
`osrep.lpr` es solo eso.

Pruebas: `tests/lib_run.sh` (un bucle de `src/lib/test_run_loop.c` sobre
`libosrep.so`: archivos, tuberías, archivos dañados, opciones malas, dos
llamadas a la vez; descriptores, hilos y RSS estables; y el mismo bucle con
AddressSanitizer contra una build con `cmem`, para que una fuga del heap de
Pascal se vea) y `src/lib/test_run_win.c` (lo mismo con HANDLEs en Windows
x64/x86).

## 3. Empaquetado y build

Modelo `libpja` (`pas/lib/build.sh`, `pjalib.pas`, `pja.h`, `test_lib.c`).

**L0, en el árbol:**

- `src/lib/osrep_lib.pas` es un `library` de FPC con `exports`,
  `IsMultiThread := True` y `threadvar` para `osrep_last_error`; cada export
  atrapa excepciones. `src/pascal/osrep_codec.pas` es la API Pascal limpia
  que usa la librería.
- Artefactos: `libosrep.so` (Linux); `include/osrep.h`; `src/lib/test_lib.c`;
  `tests/lib.sh`; `osrep.dll` (Windows x64 y x86, desde 0.0.19).
  `src/lib/osrep7z.c` compila dentro de la misma librería y
  exporta las seis funciones de 7-Zip; `tests/lib_7z.sh` arma una copia
  privada de 7-Zip con el plugin en `Codecs/`. Se publica para Linux x86_64
  y x86 y para Windows x64 y x86. `src/lib/build.sh` también tiene el caso de
  macOS, sin probar (soporte teórico).
- Build y prueba:

  ```sh
  src/lib/build.sh build/lib
  cc -O2 -Iinclude src/lib/test_lib.c -Lbuild/lib -losrep -o test_lib
  ./tests/lib.sh
  ./tests/lib_7z.sh
  ```

- Hilos: cada llamada es independiente; `osrep_last_error` es thread-local;
  `IsMultiThread` en la inicialización de la librería. El reader ya no tiene
  `FBlocks`/`FAllLiterals` globales: son campos de la instancia.
- Memoria: `osrep_free` para los buffers que devuelve la librería.

**L1, plan:**

- `libosrep.a` estática; `include/osrep_compat.h` (solo para los
  predecesores `pack*`, si alguna vez se usan como host).
- `osrep.pc` (pkg-config) y `osrep-config.cmake`.
- Linux ARM64, que hoy tiene CLI pero no librería publicada. macOS ARM64 es
  soporte teórico, sin probar.
- Windows x86: `OSREP_CALL` = `__cdecl`, como PJA; el `.dll` no debe depender
  de un runtime C++ (PJA ya lo hace).
- ABI: `OSREP_API_VERSION`, versión semver; los símbolos nuevos se agregan,
  los existentes no cambian de firma. `osrep_options.struct_size` y
  `reserved` para crecer sin romper.
- `osrep_compress_into` para el buffer del llamador.

## 4. Integración con los proyectos

### 4.0 7-Zip / 7-Zip-zstd (hecho)

`libosrep.so` es también un codec de 7-Zip, como `pja.so`: el método
`OSREP`, ID experimental `03 7F 03`. No es un compresor final; en el archivo
va delante del coder real:

```sh
7z a -m0=OSREP -m1=LZMA2 files.7z files/     # 7-Zip
7z a -m0=OSREP -m1=zstd  files.7z files/     # 7-Zip-zstd
7z x files.7z                                # necesita el plugin
```

El plugin toma el bloque sólido, llama a `osrep_compress` y entrega el
`.osr` al siguiente coder; al extraer, `osrep_decompress` hace el camino
inverso. Lee el bloque entero en memoria (el reader necesita el footer) y
escribe v6 con `-m3`. `GetMethodProperty` publica `OSREP` y `CreateEncoder`/
`CreateDecoder` son el coder de un solo stream (`ICompressCoder`); acepta
`-mmt` con `ICompressSetCoderMt`, pero en 1.0.0 no lo usa: comprime con un
hilo. Los errores se mapean a 7-Zip: datos dañados `S_FALSE` ("Data Error"),
versión nueva (`OSREP_E_VERSION`) `E_NOTIMPL` ("Unsupported Method"), memoria `E_OUTOFMEMORY`.

`tests/lib_7z.sh` compila la librería, copia `7z`/`7z.so` a un directorio
privado, pone `libosrep.so` en `Codecs/` y comprueba, en **7-Zip 25.01** y
en **7-Zip-zstd 26.02** (este último con `SEVEN_ZSTD=<dir>` y también con
`-m1=zstd`): `7z i` lista
`37F03 OSREP`; `-m0=OSREP` solo; `-m0=OSREP -m1=LZMA2`; `7z t`; un archivo
con bloques sólidos de 1 MiB (`-ms=1m`) para probar varias llamadas al
plugin; todos los archivos vuelven byte a byte; un archivo dañado falla con
"Data Error". También mide el tamaño contra LZMA2 solo: en el corpus de
prueba (2026-11-10), OSREP+LZMA2 quedó 830 bytes más chico, y OSREP+zstd fue más grande
que zstd solo (depende del corpus y del nivel; no es una promesa general).
Con bloques de 1 MiB el archivo crece (cada bloque lleva su header/footer y
su LZMA2), lo que confirma que el filtro se aplica por bloque. Es la primera
prueba de la librería en un archivador real. zpaq-std queda para después,
coordinado con su agente, porque ahí OSREP entra como fragmentador/dedup y
no como filtro de bloque.

Lo que sigue (4.1 a 4.6) es el **plan de integración del 2026-11-10**, sin
hacer. Lo que se añadió después para programas concretos fue otra cosa:
`osrep_m6.pas` para PArc y `osrep_run` para ytool.

### 4.1 PJA (primero)

PJA es el primer consumidor natural:

- mismo stack (FPC + C + asm), MIT, y ya tiene `libpja` con `pja.h` y
  `test_lib.c`; se puede copiar el patrón de build tal cual.
- Dos formas:
  1. **Enlace Pascal**: PJA importa las unidades de OSREP y usa la API
     Pascal (sin ABI C); es lo más simple para PJA y para un primer demo.
  2. **Librería C**: PJA linkea `libosrep` y usa `osrep.h`; sirve para
     probar la ABI que usarán los demás.
- Caso de uso: el stream de PJA (coeficientes JPEG) o el `.pja` completo pasa
  por OSREP como segunda etapa; medir tamaño/tiempo y round-trip. Después, un
  codec/filtro de OSREP para 7-Zip/zpaq-std, como el plugin de PJA.
- No se toca el formato `.pja` en el primer paso: es un experimento de
  tamaño/velocidad; un backend nuevo sería una versión de stream nueva.

### 4.2 PPA (MIT)

PPA ya tiene `libppa` con `ppa.h`, `ppa.so`/`.dll`/`.dylib`, filtro y plugin
de 7-Zip: es la prueba de que el patrón de `libpja` se repite en la familia.
OSREP puede probarse como segunda etapa del `.ppa` o de sus streams (medir
tamaño/tiempo y round-trip); un backend nuevo sería una versión de stream
nueva, no un cambio silencioso del `.ppa` actual.

### 4.3 PAIA (MIT)

PAIA ya es plugin de zpaq-std (`pas/plugin/paia_zpaqstd.pas`, `paia.so`) pero
todavía no tiene una librería C general. Es el primer miembro de la familia
que vive dentro de un archivador: el bloque que zpaq-std entrega al plugin se
puede medir con OSREP como preprocesado/dedup, sin adoptar el contenedor
`.osr`. Su stream cambia hasta 1.0.0; primero medir, después decidir.

### 4.4 PMPA y PRA (MIT)

Hoy son CLI sin librería propia. Son consumidores de la familia, pero no del
primer lote: cuando tengan `libpmpa`/`libpra` con el patrón de PJA/PPA, OSREP
podrá ser segunda etapa de sus streams. Mientras tanto, el consumo es por
CLI o por enlace Pascal interno, no por ABI C.

### 4.5 zpaq-std (MIT)

No usa el contenedor `.osr`: usa el fragmentador de §2.0. El
estudio `docs/zpaq-dedup-study.md` fija el plan: primero el fragmentador
exacto de zpaq (mismos fragmentos/SHA-1), después el CDC de OSREP como modo.
Los dos están hechos como parche experimental (`docs/zpaq-osrep-mode.md`).

### 4.6 Los predecesores pack (no son la familia)

`packJPG`, `packMP3`/`packMP2`, `packPNG` y `packPNM` aparecen en la columna
"Successor of" de la familia, no en la familia. Sus formatos están congelados
y no se integran con OSREP en este plan: solo se conservan como referencia de
API (la forma de 6 símbolos de §2.2) y como historia. `packPNG` es MIT, los
demás LGPL-3.0; nada de esto afecta a `libosrep`, que es MIT y se linkea con
miembros MIT de la familia.

## 5. Plan por fases (2026-11-10)

Hecho: L0, y de L1 los archivos, los hilos del encoder y Windows. El resto no
tiene fecha; ver `docs/ROADMAP.md`.

### L0 — Librería mínima (hecho, 2026-11-10)

- Núcleo accesible por una API Pascal limpia: `src/pascal/osrep_codec.pas`.
- `include/osrep.h`; `osrep_version`, `osrep_compress`, `osrep_decompress`,
  `osrep_free`, `osrep_last_error`, `osrep_options_default`.
- `src/lib/osrep_lib.pas` (`library`), `src/lib/build.sh`,
  `src/lib/test_lib.c`.
- El reader acepta un `TStream`, no solo un archivo: `DecodeToBytes` y
  `CreateFromStream`; `TArchiveReader` ya no usa estado global, así que dos
  hilos pueden descomprimir a la vez.

**Aceptación (cumplida):** un programa C comprime y descomprime el corpus,
byte a byte; el `.osr` es idéntico al del CLI con las mismas opciones
(inclusive `--seed=7`); `test_lib.c` pasa 73 checks y `tests/lib.sh` pasa
103 con el corpus; 4 hilos concurrentes pasan; los fixtures v6 y `-dup` se
leen desde la librería; `tests/lib_7z.sh` prueba `-m0=OSREP` y
`-m0=OSREP -m1=LZMA2` en 7-Zip 25.01 y 7-Zip-zstd 26.02 (también
`-m1=zstd`) con todos los archivos de vuelta. Compilar:

```sh
src/lib/build.sh build/lib
cc -O2 -Iinclude src/lib/test_lib.c -Lbuild/lib -losrep -o test_lib
./tests/lib.sh
./tests/lib_7z.sh
```

### L1 — API completa (en parte)

- Hecho: `compress_file`/`decompress_file` sobre el mismo núcleo,
  `max_output` también para `-dup`, validación de `reserved`, errores de
  E/S, `threads` en el encoder, `osrep_run` (0.0.19) y Windows x86/x64.
- Falta: `filter_encode`/`filter_decode`, `compress_into`/`compress_bound`,
  Linux ARM64, la estática y pkg-config/CMake.
- ABI: `nm` de símbolos, versión, `struct_size`, test de compatibilidad.
- Hilos: dos llamadas concurrentes; `last_error` por hilo.

**Aceptación:** la matriz de plataformas del CLI (Linux x86/x64/ARM64,
Windows x86/x64) compila y pasa `test_lib.c`.

### L2 — Dedup/fragmentos (2–3 semanas)

- `osrep_fragment_buffer`/`osrep_sha1` en modo exacto zpaq y modo OSREP.
- Tests contra los vectores de zpaq-std (ver el estudio).
- zpaq-std puede linkear la librería; el CLI de zpaq-std no cambia.

### L3 — Primeros consumidores (2–3 semanas)

- PJA: demo de segunda etapa y, si funciona, filtro/codec.
- PPA: demo de segunda etapa con `libppa`; documentar.
- PAIA: medir el bloque del plugin de zpaq-std con OSREP.
- PMPA/PRA: enlace Pascal o CLI hasta que tengan librería propia.
- Ejemplos, docs, CI de la librería.

### L4 — ABI 1.0

- Congelar la API; release 1.0 de `libosrep`; el CLI y los hosts ya la usan.

## 6. Pruebas

- `test_lib.c` estilo PJA: memoria, errores, límites, hilos y `osrep_free`;
  ya cubre round-trip, determinismo, daño/truncado, `max_output`, 4 hilos y
  la identidad con el CLI. L1 suma archivo, callbacks y la ABI completa.
- Diferencial: el `.osr` de la librería == el del CLI, byte a byte, en el
  corpus y en los fixtures.
- ABI: `nm -D`/`dumpbin` de los símbolos; cargar con `dlopen`; versión.
- Fuzz del decoder a través de la API; entradas dañadas; `max_output`.
- Matriz de plataformas y CI (Linux, Windows/wine). Hoy ningún CI corre las
  pruebas de la librería: se corren a mano.
- Familia: demo de round-trip y medición, sin cambiar los formatos.

## 7. Riesgos

| riesgo | mitigación |
|---|---|
| ABI/RTL de FPC en una librería | copiar el patrón de `libpja`; `IsMultiThread`; exports; test_lib.c |
| Excepciones que cruzan la frontera | cada export atrapa y devuelve código; `last_error` |
| Hilos | estado por llamada; thread-local; probar concurrencia |
| Windows x86 | mismo build cruzado que PJA |
| macOS | soporte teórico, sin probar |
| Formatos de la familia congelados (PJA desde 0.9.0; PPA/PAIA antes de 1.0) | no cambiarlos; segunda etapa opcional o versión nueva de stream |
| Licencias | toda la familia y zpaq-std son MIT; los `pack*` predecesores son LGPL y no se integran |
| Cambios de ABI | `struct_size`, `reserved`, semver; estable desde la 1.0.0 |
| Rendimiento | la librería no agrega copias; `compress_into`; medir |

## 8. Siguiente paso

La recomendación original (seguir con L1 y usar PJA como primer consumidor)
quedó en pausa por la decisión del 2026-11-10 que resume `docs/ROADMAP.md`.
