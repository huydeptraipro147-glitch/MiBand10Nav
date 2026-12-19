/**
 * Binary decoder & chunk reassembler matching iOS `BandPacket.swift` exactly.
 *
 * Frame layout (little-endian):
 *   [0..1]   Magic: 0x4D 0x42 ("MB")
 *   [2]      Version: 0x01
 *   [3..4]   Sequence number (UInt16)
 *   [5]      Direction enum (UInt8)
 *   [6..9]   Distance in meters (UInt32)
 *   [10..11] Heading in degrees 0..359 (UInt16)
 *   [12]     Flags (bit0 = isNavigating, bit1 = hasMiniMap)
 *   [13]     Street name UTF-8 byte length (max 120)
 *   [14..N]  Street name UTF-8 bytes
 *   [..+2]   Mini-map JPEG byte length (UInt16)
 *   [..+M]   Mini-map JPEG bytes
 *   [end-2]  CRC-16/CCITT checksum (UInt16)
 *
 * Chunk layout:
 *   [0]      chunkIndex (0-based)
 *   [1]      totalChunks
 *   [2..end] raw frame slice
 */

const DIRECTION_LABELS = {
  0: { arrow: '↑', text: 'Đi thẳng' },
  1: { arrow: '↗', text: 'Chếch phải' },
  2: { arrow: '↱', text: 'Rẽ phải' },
  3: { arrow: '↘', text: 'Rẽ gắt phải' },
  4: { arrow: '↻', text: 'Quay đầu phải' },
  5: { arrow: '↺', text: 'Quay đầu trái' },
  6: { arrow: '↙', text: 'Rẽ gắt trái' },
  7: { arrow: '↰', text: 'Rẽ trái' },
  8: { arrow: '↖', text: 'Chếch trái' },
  9: { arrow: '🏁', text: 'Đã tới đích' },
  10: { arrow: '⟳', text: 'Vòng xuyến' },
  11: { arrow: '▲', text: 'Bắt đầu' }
}

export function directionInfo(code) {
  return DIRECTION_LABELS[code] || DIRECTION_LABELS[0]
}

export function crc16CCITT(bytes, length) {
  let crc = 0xffff
  const end = typeof length === 'number' ? length : bytes.length
  for (let i = 0; i < end; i++) {
    crc ^= bytes[i] << 8
    for (let bit = 0; bit < 8; bit++) {
      if ((crc & 0x8000) !== 0) {
        crc = ((crc << 1) ^ 0x1021) & 0xffff
      } else {
        crc = (crc << 1) & 0xffff
      }
    }
  }
  return crc
}

export function decodeUTF8(bytes) {
  let out = ''
  let i = 0
  while (i < bytes.length) {
    const c = bytes[i++]
    if (c < 128) {
      out += String.fromCharCode(c)
    } else if (c > 191 && c < 224) {
      const c2 = bytes[i++]
      out += String.fromCharCode(((c & 31) << 6) | (c2 & 63))
    } else if (c > 239 && c < 365) {
      const c2 = bytes[i++]
      const c3 = bytes[i++]
      const c4 = bytes[i++]
      const code = (((c & 7) << 18) | ((c2 & 63) << 12) | ((c3 & 63) << 6) | (c4 & 63)) - 0x10000
      out += String.fromCharCode(0xd800 + (code >> 10))
      out += String.fromCharCode(0xdc00 + (code & 0x3ff))
    } else {
      const c2 = bytes[i++]
      const c3 = bytes[i++]
      out += String.fromCharCode(((c & 15) << 12) | ((c2 & 63) << 6) | (c3 & 63))
    }
  }
  return out
}

export function parseFrame(frame) {
  if (!frame || frame.length < 18) {
    throw new Error('Frame too short')
  }
  if (frame[0] !== 0x4d || frame[1] !== 0x42) {
    throw new Error('Invalid magic bytes')
  }
  if (frame[2] !== 0x01) {
    throw new Error('Unsupported protocol version: ' + frame[2])
  }

  const payloadEnd = frame.length - 2
  const expectedCrc = frame[payloadEnd] | (frame[payloadEnd + 1] << 8)
  const actualCrc = crc16CCITT(frame, payloadEnd)
  if (expectedCrc !== actualCrc) {
    throw new Error('CRC mismatch')
  }

  const sequenceNumber = frame[3] | (frame[4] << 8)
  const direction = frame[5]
  const distanceMeters =
    (frame[6] | (frame[7] << 8) | (frame[8] << 16) | (frame[9] << 24)) >>> 0
  const heading = frame[10] | (frame[11] << 8)
  const flags = frame[12]
  const isNavigating = (flags & 0x01) !== 0
  const hasMiniMap = (flags & 0x02) !== 0

  let offset = 13
  const streetLen = frame[offset++]
  const streetBytes = frame.slice(offset, offset + streetLen)
  offset += streetLen
  const streetName = decodeUTF8(streetBytes)

  const mapLen = frame[offset] | (frame[offset + 1] << 8)
  offset += 2
  const miniMapBytes = hasMiniMap && mapLen > 0 ? frame.slice(offset, offset + mapLen) : new Uint8Array(0)

  return {
    sequenceNumber,
    direction,
    distanceMeters,
    heading,
    isNavigating,
    streetName,
    miniMapBytes
  }
}

export class ChunkAssembler {
  constructor() {
    this.reset()
  }

  reset() {
    this.expectedTotal = 0
    this.chunks = {}
    this.receivedCount = 0
  }

  pushChunk(chunkBytes) {
    if (!chunkBytes || chunkBytes.length < 3) return null
    const index = chunkBytes[0]
    const total = chunkBytes[1]
    if (total === 0 || index >= total) return null

    if (total !== this.expectedTotal || index === 0) {
      this.reset()
      this.expectedTotal = total
    }

    if (!this.chunks[index]) {
      this.chunks[index] = chunkBytes.slice(2)
      this.receivedCount++
    }

    if (this.receivedCount === this.expectedTotal) {
      let totalSize = 0
      for (let i = 0; i < this.expectedTotal; i++) {
        totalSize += this.chunks[i].length
      }
      const assembled = new Uint8Array(totalSize)
      let cursor = 0
      for (let i = 0; i < this.expectedTotal; i++) {
        assembled.set(this.chunks[i], cursor)
        cursor += this.chunks[i].length
      }
      this.reset()
      return assembled
    }

    return null
  }
}
