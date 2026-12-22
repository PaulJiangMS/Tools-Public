import assert from 'node:assert/strict'
import { once } from 'node:events'
import { createServer, request } from 'node:http'
import test from 'node:test'
import { createProxy } from '../../.github/skills/codex-ghc-api-connection/scripts/api-proxy.mjs'

async function listen(context, server) {
    server.listen(0, '127.0.0.1')
    await once(server, 'listening')
    context.after(() => {
        server.close()
        server.closeAllConnections()
    })
    return 'http://127.0.0.1:' + server.address().port
}

test('untrusted and unsupported requests never consult GitHub credentials', async context => {
    let attempts = 0
    const proxy = await listen(context, createProxy('local', () => { attempts++ }))
    const auth = { Authorization: 'Bearer local' }
    assert.equal((await fetch(proxy + '/health')).status, 200)
    assert.equal((await fetch(proxy + '/models')).status, 401)
    assert.equal((await fetch(proxy + '/models', { headers: { ...auth, Origin: 'https://example.invalid' } })).status, 403)
    assert.equal((await fetch(proxy + '/other', { headers: auth })).status, 404)
    assert.equal((await fetch(proxy + '/responses', { headers: auth })).status, 404)
    assert.equal(attempts, 0)
})

test('only supported routes go to the fixed service and Responses stream back', async context => {
    const observed = []
    const upstream = await listen(context, createServer(async (incoming, outgoing) => {
        const chunks = []
        for await (const part of incoming) chunks.push(part)
        observed.push([incoming.method, incoming.url, Buffer.concat(chunks).toString()])
        if (incoming.method === 'GET') {
            outgoing.writeHead(302, { Location: 'https://example.invalid' })
        } else {
            outgoing.writeHead(200, { 'Content-Type': 'text/event-stream', 'Set-Cookie': 'ignored' })
            outgoing.write('data: first\n\n')
            outgoing.write('data: second\n\n')
        }
        outgoing.end()
    }))
    const send = (options, reply) => {
        assert.equal(options.hostname, 'api.enterprise.githubcopilot.com')
        assert.equal(options.headers.Authorization, 'Bearer upstream')
        assert.equal(options.headers['Copilot-Integration-Id'], 'codex')
        return request(upstream + options.path, { method: options.method, headers: options.headers }, reply)
    }
    const proxy = await listen(context, createProxy('local', () => 'upstream', send))
    const headers = { Authorization: 'Bearer local', 'Copilot-Integration-Id': 'ignored' }
    const response = await fetch(proxy + '/responses', { method: 'POST', headers, body: '{"stream":true}' })
    assert.equal(response.status, 200)
    assert.equal(response.headers.get('set-cookie'), null)
    assert.equal(await response.text(), 'data: first\n\ndata: second\n\n')
    const redirected = await fetch(proxy + '/models', { headers })
    assert.equal(redirected.status, 502)
    assert.deepEqual(observed, [['POST', '/responses', '{"stream":true}'], ['GET', '/models', '']])
})
