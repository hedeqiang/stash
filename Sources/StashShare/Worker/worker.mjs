// The expiry and the random token are part of the exact R2 object key. Extending
// the timestamp would address a different object. Never list or proxy arbitrary keys.
const allowed = /^\/(\d{10})-[a-f0-9]{32}\.(?:png|jpg|jpeg|heic|webp|gif|mp4|mov)$/
const headers = {
  'Cache-Control': 'private, no-store',
  'Content-Disposition': 'attachment',
  'Content-Type': 'application/octet-stream',
  'Referrer-Policy': 'no-referrer',
  'X-Content-Type-Options': 'nosniff',
  'X-Robots-Tag': 'noindex, nofollow, noarchive'
}

export default {
  async fetch(request, env) {
    if (request.method !== 'GET' && request.method !== 'HEAD') {
      return new Response(null, { status: 405, headers: { ...headers, Allow: 'GET, HEAD' } })
    }
    const { protocol, pathname, search } = new URL(request.url)
    const match = allowed.exec(pathname)
    if (protocol !== 'https:' || search || !match || Number(match[1]) * 1000 <= Date.now()) {
      return new Response(null, { status: 404, headers })
    }
    try {
      const key = 'stash' + pathname
      const head = request.method === 'HEAD'
      const object = head ? await env.FILES.head(key) : await env.FILES.get(key)
      if (!object) return new Response(null, { status: 404, headers })
      return new Response(head ? null : object.body, {
        headers: { ...headers, 'Content-Length': String(object.size) }
      })
    } catch {
      // Avoid recording URLs, keys or storage errors that may include the token.
      console.error(JSON.stringify({ event: 'bucket_read_failed' }))
      return new Response(null, { status: 503, headers })
    }
  }
}
