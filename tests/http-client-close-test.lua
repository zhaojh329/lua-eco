#!/usr/bin/env eco

local SENTINEL = {}

local function restore_modules(saved)
    for name, value in pairs(saved) do
        if value == SENTINEL then
            package.loaded[name] = nil
        else
            package.loaded[name] = value
        end
    end
end

local function with_http_client(fake_socket, fn)
    local names = {
        'eco.http.client',
        'eco.socket',
        'eco.ssl',
        'eco.file'
    }
    local saved = {}

    for _, name in ipairs(names) do
        if package.loaded[name] == nil then
            saved[name] = SENTINEL
        else
            saved[name] = package.loaded[name]
        end
    end

    package.loaded['eco.socket'] = fake_socket
    package.loaded['eco.ssl'] = { connect = fake_socket.connect_tcp }
    package.loaded['eco.file'] = {}
    package.loaded['eco.http.client'] = nil

    local ok, http_or_err = pcall(dofile, 'http/client.lua')
    if not ok then
        restore_modules(saved)
        error(http_or_err)
    end

    local run_ok, run_err = pcall(fn, http_or_err)

    restore_modules(saved)

    assert(run_ok, run_err)
end

local function make_socket(reads)
    local sock = {
        reads = reads,
        read_index = 0,
        sent = {}
    }

    function sock:send(data)
        self.sent[#self.sent + 1] = data
        return #data
    end

    function sock:read(mode)
        self.read_index = self.read_index + 1

        local item = self.reads[self.read_index]
        assert(item, 'unexpected read')

        if item[1] == false then
            return nil, item[2]
        end

        return item[1]
    end

    function sock:readfull(mode)
        return self:read(mode)
    end

    function sock:close()
        self.closed = true
    end

    return sock
end

local function make_socket_module(sock)
    return {
        is_ip_address = function()
            return true
        end,
        connect_tcp = function()
            return sock
        end
    }
end

for _, target in ipairs({
    { 'http://[::1]/', '[::1]' },
    { 'http://[::1]:8080/', '[::1]:8080' },
    { 'http://127.0.0.1:443/', '127.0.0.1:443' },
    { 'https://[::1]:80/', '[::1]:80' },
    { 'https://[::1]:443/', '[::1]' },
    { 'ws://[::1]:443/', '[::1]:443' },
    { 'wss://[::1]:80/', '[::1]:80' }
}) do
    local sock = make_socket({ { 'HTTP/1.1 204 No Content' }, { '' } })

    with_http_client(make_socket_module(sock), function(http)
        assert(http.get(target[1]))
        assert(sock.sent[1]:match('\r\nHost: ([^\r\n]+)') == target[2], sock.sent[1])
    end)
end

do
    local sock = make_socket({
        { 'HTTP/1.1 200 OK' },
        { '' },
        { 'hello' },
        { false, 'closed' }
    })

    with_http_client(make_socket_module(sock), function(http)
        local resp, err = http.request('GET', 'http://127.0.0.1/close', nil, {
            timeout = 1.0
        })

        assert(resp, err)
        assert(resp.body == 'hello')
        assert(sock.closed == true)
    end)
end

do
    local sock = make_socket({
        { 'HTTP/1.1 200 OK' },
        { '' },
        { 'partial' },
        { false, 'timeout' }
    })

    with_http_client(make_socket_module(sock), function(http)
        local resp, err = http.request('GET', 'http://127.0.0.1/slow', nil, {
            timeout = 0.1
        })

        assert(resp == nil)
        assert(err == 'read body fail: timeout')
        assert(sock.closed == true)
    end)
end

do
    local sock = make_socket({
        { 'HTTP/1.1 200 OK' },
        { '' },
        { 'partial' },
        { false, 'eof' }
    })

    with_http_client(make_socket_module(sock), function(http)
        local resp, err = http.request('GET', 'http://127.0.0.1/eof', nil, {
            timeout = 1.0
        })

        assert(resp == nil)
        assert(err == 'read body fail: eof')
        assert(sock.closed == true)
    end)
end

do
    local sock = make_socket({
        { 'HTTP/1.1 200 OK' },
        { 'Content-Length: 11' },
        { '' },
        { 'hello' },
        { ' world' }
    })

    with_http_client(make_socket_module(sock), function(http)
        local chunks = {}
        local resp, err = http.request('GET', 'http://127.0.0.1/fixed', nil, {
            timeout = 1.0,
            body_to_file = function(data)
                chunks[#chunks + 1] = data
            end
        })

        assert(resp, err)
        assert(resp.body == nil)
        assert(table.concat(chunks) == 'hello world')
        assert(sock.closed == true)
    end)
end

for _, encoding in ipairs({ 'chunked', 'Chunked', 'CHUNKED' }) do
    local sock = make_socket({
        { 'HTTP/1.1 200 OK' },
        { 'Transfer-Encoding: ' .. encoding },
        { '' },
        { '5' },
        { 'hello' },
        { '' },
        { '6' },
        { ' world' },
        { '' },
        { '0' },
        { '' }
    })

    with_http_client(make_socket_module(sock), function(http)
        local chunks = {}
        local resp, err = http.request('GET', 'http://127.0.0.1/chunked', nil, {
            timeout = 1.0,
            body_to_file = function(data)
                chunks[#chunks + 1] = data
            end
        })

        assert(resp, err)
        assert(resp.headers['transfer-encoding'] == encoding)
        assert(resp.body == nil)
        assert(#chunks == 2)
        assert(table.concat(chunks) == 'hello world')
        assert(sock.closed == true)
    end)
end

do
    local sock = make_socket({
        { 'HTTP/1.1 200 OK' },
        { '' },
        { 'hello' },
        { ' world' },
        { false, 'closed' }
    })

    with_http_client(make_socket_module(sock), function(http)
        local chunks = {}
        local resp, err = http.request('GET', 'http://127.0.0.1/close-callback', nil, {
            timeout = 1.0,
            body_to_file = function(data)
                chunks[#chunks + 1] = data
            end
        })

        assert(resp, err)
        assert(resp.body == nil)
        assert(table.concat(chunks) == 'hello world')
        assert(sock.closed == true)
    end)
end

-- /dev/full fails on write, or on close for data still buffered by stdio.
local block = string.rep('x', 4096)
for _, reads in ipairs({
    { { 'Content-Length: 1' }, { '' }, { 'x' } },
    { { 'Content-Length: 8192' }, { '' }, { block }, { block } },
    { { 'Transfer-Encoding: chunked' }, { '' }, { '2000' }, { block .. block }, { '' }, { '0' }, { '' } },
    { { '' }, { block }, { block }, { false, 'closed' } }
}) do
    table.insert(reads, 1, { 'HTTP/1.1 200 OK' })
    local sock = make_socket(reads)
    with_http_client(make_socket_module(sock), function(http)
        local resp, err = http.get('http://127.0.0.1/file', { body_to_file = '/dev/full' })
        assert(resp == nil and err:find('write body fail:', 1, true), tostring(err))
        assert(sock.closed)
    end)
end

-- Only the final response contributes headers and body data.
do
    local sock = make_socket({
        { 'HTTP/1.1 100 Continue' }, { '' },
        { 'HTTP/1.1 103 Early Hints' }, { 'Link: </style.css>' }, { '' },
        { 'HTTP/1.1 200 OK' }, { 'Content-Length: 2' }, { '' }, { 'ok' },
        { false, 'closed' }
    })
    with_http_client(make_socket_module(sock), function(http)
        local resp, err = http.get('http://127.0.0.1/hints')
        assert(resp, err)
        assert(resp.code == 200 and resp.status == 'OK' and resp.body == 'ok')
        assert(resp.headers['content-length'] == '2' and resp.headers.link == nil)
    end)
end

do
    local sock = make_socket({ { 'HTTP/1.1 103 Early Hints' }, { '' }, { false, 'closed' } })
    with_http_client(make_socket_module(sock), function(http)
        local resp, err = http.get('http://127.0.0.1/hints')
        assert(resp == nil and err == 'closed')
    end)
end

-- No reads are allowed after the response headers, even on a persistent connection.
for _, code in ipairs({ 204, 304 }) do
    local reads = { { 'HTTP/1.1 ' .. code .. ' No Body' } }
    if code == 304 then
        reads[#reads + 1] = { 'Content-Length: 6' }
    end
    reads[#reads + 1] = { '' }

    with_http_client(make_socket_module(make_socket(reads)), function(http)
        local resp, err = http.get('http://127.0.0.1/cache', {
            headers = { connection = 'keep-alive' }
        })
        assert(resp, err)
        assert(resp.code == code and resp.body == '')
    end)
end

do
    local sock = make_socket({
        { 'HTTP/1.1 103 Early Hints' }, { '' },
        { 'HTTP/1.1 304 Not Modified' }, { '' }
    })
    with_http_client(make_socket_module(sock), function(http)
        local path = os.tmpname()
        local f = assert(io.open(path, 'w'))
        assert(f:write('cached'))
        assert(f:close())

        local resp, err = http.get('http://127.0.0.1/cache', { body_to_file = path })
        local cached<close> = assert(io.open(path))
        assert(os.remove(path))
        assert(resp, err)
        assert(resp.code == 304 and resp.body == nil)
        assert(cached:read('a') == 'cached')
    end)
end

print('http close-delimited/body_to_file client tests passed')
