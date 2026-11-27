'use strict';
// Stand-in for an Epson TM printer on TCP 9100: records bytes and answers status requests.
const net = require('net');

function startFakeEpson(port) {
  const received = [];
  const server = net.createServer((sock) => {
    sock.on('data', (chunk) => {
      received.push(chunk);
      if (chunk.equals(Buffer.from([0x10, 0x04, 0x01]))) sock.write(Buffer.from([0x12]));
      if (chunk.equals(Buffer.from([0x10, 0x04, 0x04]))) sock.write(Buffer.from([0x00]));
    });
    sock.on('error', () => {});
  });
  return new Promise((resolve) => server.listen(port, '127.0.0.1', () => resolve({
    bytes: () => Buffer.concat(received),
    reset: () => { received.length = 0; },
    close: () => new Promise((r) => server.close(r)),
  })));
}

module.exports = { startFakeEpson };
