/* osrep_decompress() on a file, for tests/fuzz_v6.sh and tests/hostile.sh.
   usage: fuzz_v6_lib IN OUT; the exit code is the OSREP_E_* code. */
#include <stdio.h>
#include <stdlib.h>
#include "osrep.h"

int main(int argc, char **argv) {
  FILE *f;
  void *in, *out = NULL;
  size_t n, outn = 0;
  long size;
  int rc;
  if (argc != 3 || !(f = fopen(argv[1], "rb"))) return 99;
  fseek(f, 0, SEEK_END);
  size = ftell(f);
  rewind(f);
  in = malloc((size_t)size + 1);
  if (!in) return 99;
  n = fread(in, 1, (size_t)size, f);
  fclose(f);
  rc = osrep_decompress(in, n, &out, &outn, NULL);
  if (rc != OSREP_OK) {
    fprintf(stderr, "%s\n", osrep_last_error());
  } else {
    if (!(f = fopen(argv[2], "wb")) || fwrite(out, 1, outn, f) != outn ||
        fclose(f))
      return 99;
  }
  osrep_free(out);
  free(in);
  return rc;
}
