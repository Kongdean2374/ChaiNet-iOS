import http from 'node:http';

const port = Number(process.env.PORT || 8788);
const publicBase = process.env.PUBLIC_BASE_URL;
const serverId = process.env.SERVER_ID;
const serverCity = process.env.SERVER_CITY || 'Unknown';
const serverProvider = process.env.SERVER_PROVIDER || 'Self hosted';
const maxRequestBytes = 64 * 1024 * 1024;
const chunk = Buffer.alloc(64 * 1024, 0x5a);

if (!publicBase || !serverId || new URL(publicBase).protocol !== 'https:') {
  throw new Error('Set PUBLIC_BASE_URL to the HTTPS public URL and SERVER_ID to a stable ID');
}

const base = new URL(publicBase);
const descriptor = {
  id: serverId,
  name: `${serverCity} measurement`,
  city: serverCity,
  provider: serverProvider,
  downloadEndpoint: new URL('/__down', base).toString(),
  uploadEndpoint: new URL('/__up', base).toString(),
  pingEndpoint: new URL('/ping', base).toString()
};

const server = http.createServer((request, response) => {
  const url = new URL(request.url || '/', 'http://localhost');
  response.setHeader('Cache-Control', 'no-store');
  if (request.method === 'GET' && url.pathname === '/ping') {
    response.writeHead(200, { 'Content-Length': '0' });
    return response.end();
  }
  if (request.method === 'GET' && url.pathname === '/manifest.json') {
    const body = JSON.stringify([descriptor]);
    response.writeHead(200, { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(body) });
    return response.end(body);
  }
  if (request.method === 'GET' && url.pathname === '/__down') {
    const raw = url.searchParams.get('bytes');
    const bytes = raw && /^\d+$/.test(raw) ? Number(raw) : NaN;
    if (!Number.isSafeInteger(bytes) || bytes < 0 || bytes > maxRequestBytes) {
      response.writeHead(400);
      return response.end('Invalid bytes');
    }
    response.writeHead(200, { 'Content-Type': 'application/octet-stream', 'Content-Length': bytes });
    let remaining = bytes;
    const write = () => {
      while (remaining > 0) {
        const size = Math.min(remaining, chunk.length);
        remaining -= size;
        if (!response.write(size === chunk.length ? chunk : chunk.subarray(0, size))) {
          response.once('drain', write);
          return;
        }
      }
      response.end();
    };
    return write();
  }
  if (request.method === 'POST' && url.pathname === '/__up') {
    let received = 0;
    request.on('data', part => {
      received += part.length;
      if (received > maxRequestBytes) {
        response.writeHead(413);
        response.end();
        request.destroy();
      }
    });
    request.on('end', () => {
      if (!response.writableEnded) {
        response.writeHead(200, { 'Content-Type': 'application/json' });
        response.end(JSON.stringify({ receivedBytes: received }));
      }
    });
    return;
  }
  response.writeHead(404);
  response.end();
});

server.listen(port, '0.0.0.0');
