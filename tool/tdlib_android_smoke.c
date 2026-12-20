/* Disposable Android shell probe for an already inspected packaged library.
 * It creates no TDLib client, account or network request. */
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

typedef const char *(*td_execute_fn)(const char *);

int main(int argc, char **argv) {
  if (argc != 2) return 2;
  void *library = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
  if (!library) return 3;
  if (!dlsym(library, "td_create_client_id") || !dlsym(library, "td_send") ||
      !dlsym(library, "td_receive")) return 4;
  td_execute_fn execute = (td_execute_fn)dlsym(library, "td_execute");
  if (!execute) return 4;
  const char *version = execute("{\"@type\":\"getOption\",\"name\":\"version\"}");
  if (!version || strnlen(version, 4096) == 4096 || strchr(version, '\n')) return 5;
  puts(version);
  const char *commit = execute("{\"@type\":\"getOption\",\"name\":\"commit_hash\"}");
  if (!commit || strnlen(commit, 4096) == 4096 || strchr(commit, '\n')) return 6;
  puts(commit);
  puts("tdlib_android_smoke_ok");
  dlclose(library);
  return 0;
}
