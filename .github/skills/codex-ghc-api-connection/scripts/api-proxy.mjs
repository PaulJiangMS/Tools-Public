import { execFile } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { readFileSync, writeFileSync, renameSync, unlinkSync } from 'node:fs'
import { createServer } from 'node:http'
import { request } from 'node:https'
import { isAbsolute, basename, dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { promisify } from 'node:util'
import { pipeline } from 'node:stream/promises'

const run = promisify(execFile)
const localKey = join(dirname(fileURLToPath(import.meta.url)), 'local.key')
const service = 'codex-ghc-api-connection'
const host = '127.0.0.1'

function fail(response, status, message) {
    if (response.headersSent) return response.destroy()
    response.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' })
    response.end(JSON.stringify({ error: { message } }))
}

async function githubLogin(gh) {
    const env = { ...process.env }
    for (const name of ['GH_TOKEN', 'GH_ENTERPRISE_TOKEN', 'GITHUB_TOKEN', 'GITHUB_ENTERPRISE_TOKEN', 'GH_DEBUG']) {
        delete env[name]
    }
    env.GH_PROMPT_DISABLED = '1'
    const { stdout } = await run(gh, ['auth', 'token', '--hostname', 'github.com'], {
        env, windowsHide: true, timeout: 8000, maxBuffer: 16384
    })
    const value = stdout.trim()
    if (!value || /\s/.test(value)) throw new Error('Sign in with GitHub CLI.')
    return value
}

function forward(incoming, outgoing, token, send) {
    const headers = {
        'User-Agent': service,
        'Copilot-Integration-Id': 'codex',
        'Accept': incoming.method === 'GET' ? 'application/json' : 'text/event-stream, application/json',
        'Authorization': 'Bearer ' + token
    }
    if (incoming.method === 'POST') headers['Content-Type'] = 'application/json'
    const upstream = send({
        hostname: 'api.enterprise.githubcopilot.com',
        method: incoming.method,
        path: incoming.method === 'GET' ? '/models' : incoming.url,
        headers
    }, response => {
        if (response.statusCode >= 300 && response.statusCode < 400) {
            response.resume()
            return fail(outgoing, 502, 'Unexpected redirect from upstream.')
        }
        outgoing.writeHead(response.statusCode, {
            'Content-Type': response.headers['content-type'] || 'application/json',
            'Cache-Control': 'no-store'
        })
        pipeline(response, outgoing).catch(() => outgoing.destroy())
    })
    upstream.setTimeout(300000, () => upstream.destroy(new Error('Upstream timeout')))
    upstream.on('error', () => fail(outgoing, 502, 'Copilot request failed.'))
    outgoing.on('close', () => upstream.destroy())
    incoming.on('error', () => upstream.destroy())
    incoming.pipe(upstream)
}

export function createProxy(key, authenticate, send = request) {
    return createServer(async (incoming, outgoing) => {
        if (incoming.headers.host !== host + ':' + incoming.socket.localPort || incoming.headers.origin) {
            return fail(outgoing, 403, 'Local clients only.')
        }
        if (incoming.method === 'GET' && incoming.url === '/health') {
            outgoing.writeHead(200, { 'Content-Type': 'application/json' })
            outgoing.end(JSON.stringify({ service, pid: process.pid }))
            return
        }
        if (incoming.headers.authorization !== 'Bearer ' + key) {
            return fail(outgoing, 401, 'Local authorization required.')
        }
        const catalog = incoming.method === 'GET' && incoming.url.split('?')[0] === '/models'
        const completion = incoming.method === 'POST' && ['/responses', '/responses/compact'].includes(incoming.url)
        if (!catalog && !completion) return fail(outgoing, 404, 'Unsupported route.')
        try {
            const token = await authenticate()
            if (!outgoing.destroyed) forward(incoming, outgoing, token, send)
        } catch {
            fail(outgoing, 401, 'Check GitHub CLI sign-in.')
        }
    })
}

function start(port, gh) {
    if (!Number.isInteger(port) || port < 1 || port > 65535 ||
        !gh || !isAbsolute(gh) || basename(gh).toLowerCase() !== 'gh.exe') {
        process.exitCode = 2
        return
    }
    const key = randomBytes(32).toString('hex')
    const server = createProxy(key, () => githubLogin(gh))
    server.on('error', () => { process.exitCode = 1 })
    server.listen(port, host, () => {
        const staging = localKey + '.' + process.pid
        writeFileSync(staging, key, { flag: 'wx', mode: 0o600 })
        renameSync(staging, localKey)
    })
    const shutdown = () => {
        server.close()
        server.closeAllConnections()
    }
    process.on('SIGTERM', shutdown)
    process.on('SIGINT', shutdown)
    server.on('close', () => {
        try {
            if (readFileSync(localKey, 'utf8') === key) unlinkSync(localKey)
        } catch {}
    })
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
    const [operation, port, gh] = process.argv.slice(2)
    if (operation === 'start') {
        start(Number(port), gh)
    } else if (operation === 'credential' && !process.stdout.isTTY) {
        try {
            const key = readFileSync(localKey, 'utf8')
            if (!/^[a-f0-9]{64}$/.test(key)) throw new Error()
            process.stdout.write(key)
        } catch {
            process.exitCode = 1
        }
    } else {
        process.exitCode = 2
    }
}
