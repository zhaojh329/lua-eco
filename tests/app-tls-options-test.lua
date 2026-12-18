#!/usr/bin/env eco

-- Run from the repository root with the source modules on LUA_PATH.
local function with_modules(overrides, fn)
    local saved = {}
    for name, module in pairs(overrides) do
        saved[name] = { package.loaded[name] }
        package.loaded[name] = module
    end
    local ok, err = pcall(fn)
    for name, module in pairs(saved) do
        package.loaded[name] = module[1]
    end
    assert(ok, err)
end

local function options(insecure)
    return {
        insecure = insecure,
        ca = 'ca.pem', cert = 'cert.pem', key = 'key.pem',
        read_buffer_size = 4096, timeout = 2
    }
end

local function check_options(actual, original)
    assert(actual ~= original)
    assert(actual.insecure == nil, 'insecure reached the transport')
    for _, name in ipairs({ 'ca', 'cert', 'key', 'read_buffer_size', 'timeout' }) do
        assert(actual[name] == original[name], name .. ' was not preserved')
    end
end

-- Obsolete options are ignored regardless of their value, including through set().
for _, insecure in ipairs({ true, false, 'obsolete' }) do
    local opts = options(insecure)
    local captured
    with_modules({ ['eco.ssl'] = {
        connect = function(_, _, actual)
            captured = actual
            return nil, 'test transport stop'
        end,
        listen = function(_, _, actual)
            captured = actual
            return nil, 'test transport stop'
        end
    } }, function()
        local http = dofile('http/client.lua')
        opts.server_name = 'original.example'
        local res, err = http.get('https://127.0.0.1/', opts)
        assert(res == nil and err:find('test transport stop', 1, true))
        check_options(captured, opts)
        assert(captured.server_name == '127.0.0.1')
        assert(opts.server_name == 'original.example' and opts.insecure == insecure)

        captured = nil
        local server = dofile('http/server.lua')
        res, err = server.listen('127.0.0.1', 0, opts, function() end)
        assert(res == nil and err == 'test transport stop')
        check_options(captured, opts)
        assert(opts.insecure == insecure)

        local mqtt = dofile('mqtt.lua')
        opts.host = '127.0.0.1'
        opts.ssl = true
        local client = mqtt.new(opts)
        local reported
        client:on('error', function(message) reported = message end)
        for _, use_set in ipairs({ false, true }) do
            if use_set then
                client:set('insecure', insecure)
            end
            captured = nil
            reported = nil
            client:run()
            assert(reported == 'network: test transport stop', tostring(reported))
            check_options(captured, opts)
            assert(captured.server_name == 'original.example')
            assert(opts.insecure == insecure)
        end
        client:close()
    end)

    with_modules({ ['eco.http.client'] = {
        new = function()
            return {
                request = function(_, _, _, _, actual)
                    captured = actual
                    return nil, 'test transport stop'
                end
            }
        end
    } }, function()
        local ws = dofile('websocket.lua')
        captured = nil
        local res, err = ws.connect('wss://127.0.0.1/', opts)
        assert(res == nil and err == 'test transport stop')
        assert(captured.insecure == nil)
        for _, name in ipairs({ 'ca', 'cert', 'key', 'timeout' }) do
            assert(captured[name] == opts[name])
        end
        assert(opts.insecure == insecure)
    end)
end

print('application TLS option tests passed')
