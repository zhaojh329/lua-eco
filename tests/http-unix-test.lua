#!/usr/bin/env eco

local file = require 'eco.file'
local socket = require 'eco.socket'
local sys = require 'eco.sys'
local test = require 'test'

local path = string.format('/tmp/eco-http-unix-test-%d.sock', sys.getpid())
if file.access(path) then
    os.remove(path)
end

local function request(lines, expected_status)
    local client = assert(socket.connect_unix(path))
    local data = table.concat(lines, '\r\n') .. '\r\n\r\n'
    local written, err = client:send(data, 1.0)
    assert(written == #data, err)

    local status = assert(client:read('l', 1.0))
    assert(status:match('^HTTP/1%.1 (%d%d%d) ') == expected_status, status)

    local headers = {}
    while true do
        local line = assert(client:read('l', 1.0))
        if line == '' then break end

        local name, value = line:match('^([^:]+):%s*(.*)$')
        assert(name, line)
        headers[name:lower()] = value
    end
    return client, headers
end

local function check_responses()
    test.wait_until('unix HTTP socket', function()
        return file.access(path)
    end, 1.0, 0.01)

    local client, headers = request({
        'GET /hello HTTP/1.1',
        'Host: localhost',
        'Connection: close'
    }, '200')
    assert(headers['content-length'] == '5')
    assert(client:readfull(5, 1.0) == 'hello')
    client:close()

    client, headers = request({
        'GET /ws HTTP/1.1',
        'Host: localhost',
        'Connection: Upgrade',
        'Upgrade: websocket',
        'Sec-WebSocket-Version: 13',
        'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ=='
    }, '101')
    assert(headers.upgrade:lower() == 'websocket')
    assert(headers.connection:lower() == 'upgrade')
    assert(headers['sec-websocket-accept'] == 's3pPLMBiTxaQ9kYGzzhZRbK+xOo=')
    -- Final, unmasked text frame with a five-byte payload.
    assert(client:readfull(7, 1.0) == '\x81\x05hello')
    client:close()
end

test.run_case_async('http server on unix socket', function()
    local pid, err = sys.spawn(function()
        local http = require 'eco.http.server'
        local websocket = require 'eco.websocket'

        local function handler(con, req)
            if req.path == '/ws' then
                local ws, upgrade_err = websocket.upgrade(con, req)
                assert(ws, upgrade_err)
                assert(ws:send_text('hello'))
                return
            end

            assert(req.path == '/hello')
            con:add_header('content-length', '5')
            con:send('hello')
        end

        local _, listen_err = http.listen_unix(path, {
            http_keepalive = 2
        }, handler)
        assert(listen_err == nil, listen_err)
    end)
    assert(pid, err)

    local ok, check_err = pcall(check_responses)
    local kill_ok, kill_err = sys.kill(pid, sys.SIGKILL)
    if file.access(path) then
        os.remove(path)
    end
    if kill_ok then
        test.wait_until('unix HTTP server exit', function()
            -- The scheduler may already have reaped the child.
            return sys.waitpid(pid) ~= 0
        end, 1.0, 0.01)
    end
    assert(ok, check_err)
    assert(kill_ok, kill_err)
end)

print('http unix tests passed')
