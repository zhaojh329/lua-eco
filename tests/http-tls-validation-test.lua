#!/usr/bin/env eco

-- Generate a fresh certificate as in ssl-validation-test.lua, then run:
-- eco http-tls-validation-test.lua /tmp/eco-validation.crt /tmp/eco-validation.key

local ssl = require 'eco.ssl'
local http = require 'eco.http.client'
local test = require 'test'
local cert = assert(arg[1], 'certificate path required')
local key = assert(arg[2], 'private key path required')

for _, case in ipairs({
    { name = 'trusted', host = '127.0.0.1', ca = cert, success = true },
    { name = 'untrusted', host = '127.0.0.1' },
    { name = 'identity mismatch', host = '127.0.0.2', ca = cert }
}) do
    for _, insecure in ipairs({ false, true }) do
        test.run_case_async(case.name .. ' insecure=' .. tostring(insecure), function()
            local server<close> = assert(ssl.listen(case.host, 0, { cert = cert, key = key }))
            local addr = assert(server.sock:getsockname())
            eco.run(function()
                local peer<close> = server:accept()
                if peer then
                    local line = peer:read('l', 1)
                    if line then
                        repeat
                            line = peer:read('l', 1)
                        until not line or line == ''
                        peer:send('HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok')
                    end
                end
            end)

            local opts = { ca = case.ca, insecure = insecure, timeout = 1 }
            local res, err = http.get('https://' .. case.host .. ':' .. addr.port .. '/', opts)
            if case.success then
                assert(res and res.code == 200 and res.body == 'ok', tostring(err))
            else
                assert(res == nil and type(err) == 'string' and
                       err:lower():find('certificate', 1, true),
                       'expected certificate verification failure, got: ' .. tostring(err))
            end
            assert(opts.insecure == insecure)
        end)
    end
end

print('HTTP TLS validation tests passed')
