import * as Y from 'yjs';
import * as sync from 'y-protocols/sync';
import {
  Awareness,
  applyAwarenessUpdate,
  encodeAwarenessUpdate,
  removeAwarenessStates,
} from 'y-protocols/awareness';
import * as encoding from 'lib0/encoding';
import * as decoding from 'lib0/decoding';
import { fromBase64, toBase64 } from 'lib0/buffer';

export function createDraftSession(onChange, onStatus, onPresence) {
  const doc = new Y.Doc();
  const text = doc.getText('reply');
  const awareness = new Awareness(doc);
  let socket;
  let room;
  let destroyed = false;
  const remote = Symbol('provider');
  const send = (kind, write) => {
    if (socket?.readyState !== 1) return;
    const encoder = encoding.createEncoder();
    encoding.writeVarUint(encoder, kind);
    write(encoder);
    socket.send(encoding.toUint8Array(encoder));
  };
  const presence = ids =>
    send(1, encoder =>
      encoding.writeVarUint8Array(
        encoder,
        encodeAwarenessUpdate(awareness, ids)
      )
    );

  doc.on('update', (update, origin) => {
    if (origin !== remote)
      send(0, encoder => sync.writeUpdate(encoder, update));
  });
  text.observe(() => onChange(text.toString()));
  awareness.on('change', () => onPresence(awareness.getStates().size));
  awareness.on('update', ({ added, updated, removed }, origin) => {
    if (origin !== remote) presence([...added, ...updated, ...removed]);
  });

  function receive(data) {
    if (!(data instanceof ArrayBuffer) || data.byteLength > 524288)
      throw new Error('Invalid collaboration frame');
    const decoder = decoding.createDecoder(new Uint8Array(data));
    const kind = decoding.readVarUint(decoder);
    if (kind === 1) {
      applyAwarenessUpdate(
        awareness,
        decoding.readVarUint8Array(decoder),
        remote
      );
      return;
    }
    if (kind !== 0) throw new Error('Unsupported collaboration frame');
    const encoder = encoding.createEncoder();
    encoding.writeVarUint(encoder, 0);
    const type = sync.readSyncMessage(decoder, encoder, doc, remote);
    if (encoding.length(encoder) > 1)
      socket.send(encoding.toUint8Array(encoder));
    if (type === sync.messageYjsSyncStep2) onStatus('live');
  }

  function connect(session, Transport = WebSocket) {
    const endpoint = new URL(session.url);
    if (
      destroyed ||
      (room && room !== session.url) ||
      session.contract !== 'contracts.collab.yjs.ws.v1' ||
      endpoint.protocol !== 'wss:' ||
      endpoint.username ||
      endpoint.password ||
      endpoint.search ||
      endpoint.hash
    )
      throw new Error('Invalid draft session');
    room = session.url;
    socket?.close();
    if (session.checkpoint)
      Y.applyUpdate(doc, fromBase64(session.checkpoint), remote);
    const current = new Transport(room, [
      'r11.yjs.v1',
      'grant.' + session.ticket,
    ]);
    socket = current;
    current.binaryType = 'arraybuffer';
    onStatus('connecting');
    current.onopen = () => {
      if (current !== socket || destroyed) return;
      send(0, encoder => sync.writeSyncStep1(encoder, doc));
      awareness.setLocalStateField('actor', session.actor);
    };
    current.onmessage = event => {
      if (current !== socket || destroyed) return;
      try {
        receive(event.data);
      } catch {
        current.close(4002, 'Invalid frame');
      }
    };
    current.onclose = event => {
      if (current !== socket || destroyed) return;
      socket = null;
      removeAwarenessStates(
        awareness,
        [...awareness.getStates().keys()].filter(id => id !== doc.clientID),
        remote
      );
      onStatus(
        [4001, 4003, 4401, 4403].includes(event.code) ? 'denied' : 'offline'
      );
    };
  }

  function edit(next) {
    if (destroyed || next.length > 32000) return;
    const old = text.toString();
    let start = 0;
    for (
      ;
      start < Math.min(old.length, next.length) && old[start] === next[start];
      start += 1
    ) {
      // Keep the common prefix's Yjs identities.
    }
    let end = 0;
    for (
      ;
      end < Math.min(old.length, next.length) - start &&
      old[old.length - end - 1] === next[next.length - end - 1];
      end += 1
    ) {
      // Preserve concurrent edits outside the replaced range.
    }
    doc.transact(() => {
      const removed = old.length - start - end;
      if (removed) text.delete(start, removed);
      const addition = next.slice(start, next.length - end);
      if (addition) text.insert(start, addition);
    });
  }

  function destroy() {
    destroyed = true;
    awareness.destroy();
    socket?.close();
    socket = null;
    doc.destroy();
  }

  return {
    connect,
    edit,
    destroy,
    checkpoint: () => toBase64(Y.encodeStateAsUpdate(doc)),
    vector: () => Y.encodeStateVector(doc),
    delta: vector => Y.encodeStateAsUpdate(doc, vector),
    merge: bytes => Y.applyUpdate(doc, bytes),
    value: () => text.toString(),
  };
}
