/* SPDX-License-Identifier: MIT */
/* Use the real SSL context and backend with a test-only default CA file.
 * Build from the repository root (OpenSSL build):
 * cc -shared -fPIC -Wall -Werror -I. $(pkg-config --cflags lua5.4) \
 *   ssl.c tests/ssl-ca-glob.c build/ssl/libxssl.a -Wl,--wrap=glob \
 *   $(pkg-config --libs lua5.4 openssl) -o build/ssl_ca_glob.so
 * Run as described in ssl-validation-test.lua.
 */

#include <glob.h>
#include <stdlib.h>
#include <string.h>

#include "eco.h"

static int lookups;

int luaopen_eco_internal_ssl(lua_State *L);
int __real_glob(const char *pattern, int flags, int (*errfunc)(const char *, int), glob_t *gl);

int __wrap_glob(const char *pattern, int flags, int (*errfunc)(const char *, int), glob_t *gl)
{
    if (!strcmp(pattern, "/etc/ssl/certs/*.crt")) {
        lookups++;
        pattern = getenv("ECO_TEST_CA_FILE");
        if (!pattern)
            return GLOB_NOMATCH;
    }

    return __real_glob(pattern, flags, errfunc, gl);
}

static int default_ca_lookups(lua_State *L)
{
    lua_pushinteger(L, lookups);
    return 1;
}

int luaopen_ssl_ca_glob(lua_State *L)
{
    luaopen_eco_internal_ssl(L);
    lua_pushcfunction(L, default_ca_lookups);
    lua_setfield(L, -2, "default_ca_lookups");
    return 1;
}
