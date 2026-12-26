# OSREP — rumbo del proyecto

**Revisado el 2026-12-24, con OSREP 1.0.0.** Resume qué está hecho, qué falta
para la 1.0.0 y qué tiene que decidir Wira. El plan original del 2026-11-10
queda resumido al final. Las novedades de cada versión están en
`docs/release-*.md`.

## Meta

Ser mejor que:

- **SREP 3.93a** (Bulat Ziganshin), el preprocesador LZ77 de referencia;
- **REP** (FreeArc);
- **Omega SREP 3.0.0**, el proyecto anterior y su formato v6;
- el **deduplicador de zpaq-std / zpaqfranz**.

"Mejor" se mide, no se afirma: tamaño, tiempo y memoria, al comprimir y al
descomprimir, con el mismo corpus y el mismo backend. Los números van con
fecha y versión en `docs/scoreboard.md`.

## Hecho (1.0.0)

- **Formatos:** v6 (`-m0`..`-m5`, `-dup`, congelado el 2026-12-24) y v7 (`-m6`,
  congelado en 0.0.15).
  Se leen los dos, y también los v6 de los fixtures de Omega SREP 3.0.0.
- **Métodos:** `-m0`..`-m6`, `-dup`. El default de la CLI es `-m6` desde
  0.0.15.
- **CLI:** contrato en `spec/cli.md`. Incluye stdin/stdout, `-t`, `-mem`,
  `-M`, `-v`, `-delete`, `--temp`, `--recompress` y muchas opciones de srep.
- **Memoria:** encoder `-m6` por posición (0.0.15; búfer de 8 MiB desde
  0.1.0), decoder v6 por bloques o por ventana (0.0.13 y 0.0.14) y decoder v7
  por páginas (0.0.15).
- **C nativo:** chunkers, match finders, CRC-32C y el NH de VHASH, cada uno
  con su referencia en Pascal.
- **Para otros programas:** `libosrep` con `osrep_run` (0.0.19), el plugin de
  7-Zip, y las unidades Pascal `osrep_m6.pas` (0.0.16, con hilos desde 0.1.1)
  y `osrep_cli.pas`.
- **zpaq-std:** el fragmentador de OSREP existe como parche experimental
  (`docs/zpaq-osrep-mode.md`).
- **Fallos con pérdida de datos** que encontró la auditoría del 2026-12-24:
  corregidos en 0.1.2 y 0.1.3 (`docs/release-*.md`).
- **Archivos hostiles** (0.1.3): los tamaños se comprueban antes de
  reservar memoria y el trabajo está acotado (`tests/hostile.sh`,
  `tests/fuzz_v6.sh`).
- **CI** (0.1.3): Linux x86_64, x86 y ARM64, y Windows x64 y x86.
- **0.2.0:** método 6 en la API de C (API 3), salidas de la librería
  sin archivos a medias, `-i` con el formato real, y pruebas automáticas de
  más de 4 GiB (`tests/big_2gib.sh`). `--for=xz|zstd|zpaq`: `-m6` ajustado al
  compresor de atrás, con el formato v7, también en las bibliotecas.
- **OREP:** producto aparte, con sus propias versiones (`docs/orep.md`).

## Para una 1.x

- `-m6` más rápido y con menos memoria: SREP sigue siendo más rápido
  (`docs/benchmarks.md`).
- Comentarios de loly y PArc sobre la API; ytool probó la 0.2.1 sin fallos.

## Decisiones de Wira (2026-12-24)

- La promesa de estabilidad de la serie 1.x es la del README, *Stability*. No
  incluye que dos versiones escriban los mismos bytes.
- El formato v8 (`spec/format-v8.md`, `-m7`) salió como borrador en la 1.1.0 y
  quedó **congelado en la 1.3.0** (2026-12-25), después de que lo probaran ytool
  y loly. `-m7` usa `-l128` por defecto. Los borradores de la 1.1.x se dejaron de
  leer, por decisión de Wira.
- v6 y v7 quedan congelados, y toda la serie 1.x los lee; v8 también, desde la
  1.3.0.
- `libosrep` entra en la promesa de estabilidad de la 1.0.0, después de probarla
  en la 0.2.0.

Decidido: la versión estable es la 1.0.0 con el tag **`osrep-v1.0.0`** (Wira,
2026-12-24), porque `v1.0.0` ya existe y es del proyecto anterior.

## Plataformas

Linux x86_64, x86 y ARM64, y Windows x64 y x86. **macOS es soporte teórico,
sin probar** (decisión de Wira, 2026-12-23).

## Historia: el plan del 2026-11-10

Wira decidió terminar primero el preprocesador, el formato, la CLI y el motor
de dedup, y dejar **congeladas** la librería, el plugin de 7-Zip y las
integraciones (PJA y su familia, zpaq-std). Después se añadió a la librería
lo que pidieron programas concretos: la API embebible de `-m6` (0.0.16, para
PArc) y `osrep_run` (0.0.19, para ytool). Las funciones que ya había
conservan su firma desde 0.0.14.
