export class IconSpec {
  path: string = '';
  filled: boolean = false;

  constructor(path: string, filled: boolean) {
    this.path = path;
    this.filled = filled;
  }
}

/**
 * A compact, self-contained icon set drawn with ArkUI Shape/Path.
 * Keeping icons as path data avoids extra dependencies and keeps every
 * glyph crisp at any density.
 */
export class Icons {
  static get(name: string): IconSpec {
    switch (name) {
      case 'monitor':
        return new IconSpec('M2 5a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2z M8 21h8 M12 17v4', false);
      case 'laptop':
        return new IconSpec('M20 16V7a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v9 M4 16h16l1.28 2.55a1 1 0 0 1-.9 1.45H3.62a1 1 0 0 1-.9-1.45z', false);
      case 'phone':
        return new IconSpec('M7 2h10a2 2 0 0 1 2 2v16a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2z M12 18h.01', false);
      case 'tablet':
        return new IconSpec('M4 2h16a2 2 0 0 1 2 2v16a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2z M12 18h.01', false);
      case 'grid':
        return new IconSpec('M3 3h7v7H3z M14 3h7v7h-7z M14 14h7v7h-7z M3 14h7v7H3z', false);
      case 'plus':
        return new IconSpec('M12 5v14 M5 12h14', false);
      case 'x':
        return new IconSpec('M18 6L6 18 M6 6l12 12', false);
      case 'close':
        return new IconSpec('M18 6L6 18 M6 6l12 12', false);
      case 'shutdown':
        return new IconSpec('M12 2v10 M18.36 6.64a9 9 0 1 1-12.73 0', false);
      case 'check':
        return new IconSpec('M20 6L9 17l-5-5', false);
      case 'chevronRight':
        return new IconSpec('M9 18l6-6-6-6', false);
      case 'chevronLeft':
        return new IconSpec('M15 18l-6-6 6-6', false);
      case 'chevronDown':
        return new IconSpec('M6 9l6 6 6-6', false);
      case 'chevronUp':
        return new IconSpec('M6 15l6-6 6 6', false);
      case 'arrowLeft':
        return new IconSpec('M19 12H5 M12 19l-7-7 7-7', false);
      case 'arrowRight':
        return new IconSpec('M5 12h14 M12 5l7 7-7 7', false);
      case 'arrowUp':
        return new IconSpec('M12 19V5 M5 12l7-7 7 7', false);
      case 'arrowDown':
        return new IconSpec('M12 5v14 M19 12l-7 7-7-7', false);
      case 'arrowUpRight':
        return new IconSpec('M7 17L17 7 M7 7h10v10', false);
      case 'search':
        return new IconSpec('M11 19a8 8 0 1 0 0-16 8 8 0 0 0 0 16z M21 21l-4.35-4.35', false);
      case 'bell':
        return new IconSpec('M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9 M10.3 21a1.94 1.94 0 0 0 3.4 0', false);
      case 'more':
        return new IconSpec('M5 12h.01 M12 12h.01 M19 12h.01', false);
      case 'wifi':
        return new IconSpec('M5 12.55a11 11 0 0 1 14.08 0 M1.42 9a16 16 0 0 1 21.16 0 M8.53 16.11a6 6 0 0 1 6.95 0 M12 20h.01', false);
      case 'wifiOff':
        return new IconSpec('M1 1l22 22 M16.72 11.06A10.94 10.94 0 0 1 19 12.55 M5 12.55a10.94 10.94 0 0 1 5.17-2.39 M10.71 5.05A16 16 0 0 1 22.58 9 M1.42 9a15.91 15.91 0 0 1 4.7-2.88 M8.53 16.11a6 6 0 0 1 6.95 0 M12 20h.01', false);
      case 'lock':
        return new IconSpec('M5 11h14a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-7a2 2 0 0 1 2-2z M7 11V7a5 5 0 0 1 10 0v4', false);
      case 'unlock':
        return new IconSpec('M5 11h14a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-7a2 2 0 0 1 2-2z M7 11V7a5 5 0 0 1 9.9-1', false);
      case 'play':
        return new IconSpec('M8 5v14l11-7z', true);
      case 'pause':
        return new IconSpec('M8 5h3v14H8z M13 5h3v14h-3z', true);
      case 'playCircle':
        return new IconSpec('M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20z M10 8l6 4-6 4z', false);
      case 'volume':
        return new IconSpec('M11 5L6 9H2v6h4l5 4V5z M15.54 8.46a5 5 0 0 1 0 7.07 M19.07 4.93a10 10 0 0 1 0 14.14', false);
      case 'volumeOff':
        return new IconSpec('M11 5L6 9H2v6h4l5 4V5z M22 9l-6 6 M16 9l6 6', false);
      case 'keyboard':
        return new IconSpec('M3 5h18a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H3a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2z M6 9h.01 M10 9h.01 M14 9h.01 M18 9h.01 M6 13h.01 M10 13h.01 M14 13h.01 M18 13h.01 M8 17h8', false);
      case 'mouse':
        return new IconSpec('M5 9a7 7 0 0 1 14 0v6a7 7 0 0 1-14 0z M12 2v7', false);
      case 'mousePointer':
        return new IconSpec('M3 3l7.07 16.97 2.51-7.39 7.39-2.51L3 3z', true);
      case 'expand':
        return new IconSpec('M8 3H5a2 2 0 0 0-2 2v3 M21 8V5a2 2 0 0 0-2-2h-3 M3 16v3a2 2 0 0 0 2 2h3 M16 21h3a2 2 0 0 0 2-2v-3', false);
      case 'compress':
        return new IconSpec('M8 3v3a2 2 0 0 1-2 2H3 M21 8h-3a2 2 0 0 1-2-2V3 M3 16h3a2 2 0 0 1 2 2v3 M16 21v-3a2 2 0 0 1 2-2h3', false);
      case 'power':
        return new IconSpec('M18.36 6.64a9 9 0 1 1-12.73 0 M12 2v10', false);
      case 'copy':
        return new IconSpec('M9 9h11a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H9a2 2 0 0 1-2-2v-9a2 2 0 0 1 2-2z M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1', false);
      case 'qr':
        return new IconSpec('M3 3h7v7H3z M14 3h7v7h-7z M3 14h7v7H3z M14 14h3v3h-3z M21 14v3 M18 21h3 M14 21h1 M21 18v3', false);
      case 'link':
        return new IconSpec('M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71 M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71', false);
      case 'bolt':
        return new IconSpec('M13 2L3 14h9l-1 8 10-12h-9l1-8z', false);
      case 'clock':
        return new IconSpec('M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20z M12 6v6l4 2', false);
      case 'trash':
        return new IconSpec('M3 6h18 M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6 M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2', false);
      case 'edit':
        return new IconSpec('M17 3a2.828 2.828 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5z', false);
      case 'pen':
        return new IconSpec('M12 19l7-7 3 3-7 7-3-3z M18 13l-1.5-7.5L2 2l3.5 14.5L13 18l5-5z M2 2l7.586 7.586', false);
      case 'shield':
        return new IconSpec('M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z', false);
      case 'shieldCheck':
        return new IconSpec('M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z M9 12l2 2 4-4', false);
      case 'sparkles':
        return new IconSpec('M12 3l1.9 4.6L18.5 9.5l-4.6 1.9L12 16l-1.9-4.6L5.5 9.5l4.6-1.9L12 3z M5 3v4 M3 5h4 M19 17v4 M17 19h4', false);
      case 'globe':
        return new IconSpec('M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20z M2 12h20 M12 2a15.3 15.3 0 0 1 4 10 15.3 15.3 0 0 1-4 10 15.3 15.3 0 0 1-4-10 15.3 15.3 0 0 1 4-10z', false);
      case 'mail':
        return new IconSpec('M4 4h16a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2z M22 6l-10 7L2 6', false);
      case 'key':
        return new IconSpec('M21 2l-2 2 M15.5 7.5l3 3L22 7l-3-3 M10.39 9.61a5.5 5.5 0 1 1-7.78 7.78 5.5 5.5 0 0 1 7.78-7.78z M10.39 9.61L15.5 7.5', false);
      case 'moon':
        return new IconSpec('M21 12.79A9 9 0 1 1 11.21 3 7 7 0 0 0 21 12.79z', false);
      case 'sun':
        return new IconSpec('M12 17a5 5 0 1 0 0-10 5 5 0 0 0 0 10z M12 1v2 M12 21v2 M4.22 4.22l1.42 1.42 M18.36 18.36l1.42 1.42 M1 12h2 M21 12h2 M4.22 19.78l1.42-1.42 M18.36 5.64l1.42-1.42', false);
      case 'refresh':
      case 'sync':
        return new IconSpec('M23 4v6h-6 M1 20v-6h6 M3.51 9a9 9 0 0 1 14.85-3.36L23 10 M1 14l4.64 4.36A9 9 0 0 0 20.49 15', false);
      case 'download':
        return new IconSpec('M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4 M7 10l5 5 5-5 M12 15V3', false);
      case 'upload':
        return new IconSpec('M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4 M17 8l-5-5-5 5 M12 3v12', false);
      case 'folder':
        return new IconSpec('M22 19a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h5l2 3h9a2 2 0 0 1 2 2z', false);
      case 'file':
        return new IconSpec('M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z M14 2v6h6 M16 13H8 M16 17H8 M10 9H8', false);
      case 'terminal':
        return new IconSpec('M4 17l6-6-6-6 M12 19h8', false);
      case 'gamepad':
        return new IconSpec('M6 12h4 M8 10v4 M15 13h.01 M18 11h.01 M17.32 5H6.68a4 4 0 0 0-3.978 3.59c-.006.052-.01.101-.017.152C2.604 9.416 2 14.456 2 16a3 3 0 0 0 3 3c1 0 1.5-.5 2-1l1.414-1.414A2 2 0 0 1 9.828 16h4.344a2 2 0 0 1 1.414.586L17 18c.5.5 1 1 2 1a3 3 0 0 0 3-3c0-1.545-.604-6.584-.685-7.258-.007-.05-.011-.1-.017-.151A4 4 0 0 0 17.32 5z', false);
      case 'layers':
        return new IconSpec('M12 2L2 7l10 5 10-5-10-5z M2 17l10 5 10-5 M2 12l10 5 10-5', false);
      case 'video':
        return new IconSpec('M23 7l-7 5 7 5V7z M1 5h15a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H1a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2z', false);
      case 'camera':
        return new IconSpec('M23 19a2 2 0 0 1-2 2H3a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h4l2-3h6l2 3h4a2 2 0 0 1 2 2z M12 17a4 4 0 1 0 0-8 4 4 0 0 0 0 8z', false);
      case 'phoneCall':
        return new IconSpec('M22 16.92v3a2 2 0 0 1-2.18 2 19.79 19.79 0 0 1-8.63-3.07 19.5 19.5 0 0 1-6-6 19.79 19.79 0 0 1-3.07-8.67A2 2 0 0 1 4.11 2h3a2 2 0 0 1 2 1.72c.127.96.361 1.903.7 2.81a2 2 0 0 1-.45 2.11L8.09 9.91a16 16 0 0 0 6 6l1.27-1.27a2 2 0 0 1 2.11-.45c.907.339 1.85.573 2.81.7A2 2 0 0 1 22 16.92z', false);
      case 'server':
        return new IconSpec('M4 2h16a2 2 0 0 1 2 2v4a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2z M4 14h16a2 2 0 0 1 2 2v4a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2v-4a2 2 0 0 1 2-2z M6 6h.01 M6 18h.01', false);
      case 'cpu':
        return new IconSpec('M4 4h16v16H4z M9 9h6v6H9z M9 1v3 M15 1v3 M9 20v3 M15 20v3 M20 9h3 M20 14h3 M1 9h3 M1 14h3', false);
      case 'home':
        return new IconSpec('M3 9l9-7 9 7v11a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z M9 22V12h6v10', false);
      case 'devices':
        return new IconSpec('M2 5a2 2 0 0 1 2-2h10a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2z M8 21h8 M12 17v4 M18 8h3a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2h-3', false);
      case 'settings':
        return new IconSpec('M4 21v-7 M4 10V3 M12 21v-9 M12 8V3 M20 21v-5 M20 12V3 M1 14h6 M9 8h6 M17 16h6', false);
      case 'user':
        return new IconSpec('M20 21v-2a4 4 0 0 0-4-4H8a4 4 0 0 0-4 4v2 M12 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8', false);
      case 'logout':
        return new IconSpec('M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4 M16 17l5-5-5-5 M21 12H9', false);
      case 'eye':
        return new IconSpec('M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7-10-7-10-7z M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6', false);
      case 'eyeOff':
        return new IconSpec('M17.94 17.94A10.07 10.07 0 0 1 12 20c-7 0-11-8-11-8a18.45 18.45 0 0 1 5.06-5.94 M9.9 4.24A9.12 9.12 0 0 1 12 4c7 0 11 8 11 8a18.5 18.5 0 0 1-2.16 3.19 M14.12 14.12a3 3 0 1 1-4.24-4.24 M1 1l22 22', false);
      case 'route':
        return new IconSpec('M3 12h4l3-9 4 18 3-9h4', false);
      case 'signal':
        return new IconSpec('M2 20h.01 M7 20v-4 M12 20v-8 M17 20V8 M22 4v16', false);
      case 'cloud':
        return new IconSpec('M18 10h-1.26A8 8 0 1 0 9 20h9a5 5 0 0 0 0-10z', false);
      case 'cloudCheck':
        return new IconSpec('M18 10h-1.26A8 8 0 1 0 9 20h9a5 5 0 0 0 0-10z M9 15l2 2 4-4', false);
      case 'star':
        return new IconSpec('M12 2l3.09 6.26L22 9.27l-5 4.87 1.18 6.88L12 17.77l-6.18 3.25L7 14.14 2 9.27l6.91-1.01L12 2z', false);
      case 'heart':
        return new IconSpec('M20.84 4.61a5.5 5.5 0 0 0-7.78 0L12 5.67l-1.06-1.06a5.5 5.5 0 0 0-7.78 7.78l1.06 1.06L12 21.23l7.78-7.78 1.06-1.06a5.5 5.5 0 0 0 0-7.78z', false);
      case 'history':
        return new IconSpec('M3 3v5h5 M3.05 13A9 9 0 1 0 6 5.3L3 8 M12 7v5l4 2', false);
      case 'addCircle':
        return new IconSpec('M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20z M12 8v8 M8 12h8', false);
      case 'removeCircle':
        return new IconSpec('M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20z M8 12h8', false);
      case 'drag':
        return new IconSpec('M9 5h.01 M9 12h.01 M9 19h.01 M15 5h.01 M15 12h.01 M15 19h.01', false);
      case 'menu':
        return new IconSpec('M3 12h18 M3 6h18 M3 18h18', false);
      case 'mic':
        return new IconSpec('M12 2a3 3 0 0 0-3 3v7a3 3 0 0 0 6 0V5a3 3 0 0 0-3-3z M19 10v2a7 7 0 0 1-14 0v-2 M12 19v4 M8 23h8', false);
      case 'micOff':
        return new IconSpec('M1 1l22 22 M9 9v3a3 3 0 0 0 5.12 2.12 M15 9.34V5a3 3 0 0 0-5.94-.6 M19 10v2a7 7 0 0 1-.11 1.23 M5 10v2a7 7 0 0 0 12 5 M12 19v4 M8 23h8', false);
      case 'headphones':
        return new IconSpec('M3 18v-6a9 9 0 0 1 18 0v6 M21 19a2 2 0 0 1-2 2h-1a2 2 0 0 1-2-2v-3a2 2 0 0 1 2-2h3z M3 19a2 2 0 0 0 2 2h1a2 2 0 0 0 2-2v-3a2 2 0 0 0-2-2H3z', false);
      case 'hand':
        return new IconSpec('M18 11V6a2 2 0 0 0-4 0v5 M14 10V4a2 2 0 0 0-4 0v6 M10 10.5V6a2 2 0 0 0-4 0v8 M18 8a2 2 0 0 1 4 0v6a8 8 0 0 1-8 8h-2c-2.8 0-4.5-.86-5.99-2.34l-3.6-3.6a2 2 0 0 1 2.83-2.82L7 15', false);
      case 'rotate':
        return new IconSpec('M23 4v6h-6 M1 20v-6h6 M3.51 9a9 9 0 0 1 14.85-3.36L23 10 M1 14l4.64 4.36A9 9 0 0 0 20.49 15', false);
      case 'pin':
        return new IconSpec('M21 10c0 7-9 13-9 13s-9-6-9-13a9 9 0 0 1 18 0z M12 13a3 3 0 1 0 0-6 3 3 0 0 0 0 6', false);
      case 'external':
        return new IconSpec('M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6 M15 3h6v6 M10 14L21 3', false);
      case 'code':
        return new IconSpec('M16 18l6-6-6-6 M8 6l-6 6 6 6', false);
      case 'palette':
        return new IconSpec('M12 22a10 10 0 1 1 0-20c5.5 0 10 3.5 10 8 0 2.5-2 4-4 4h-2a2 2 0 0 0-2 2c0 .5.2 1 .5 1.5.3.5.5 1 .5 1.5a3 3 0 0 1-3 3z M7.5 10.5h.01 M12 7.5h.01 M16.5 10.5h.01', false);
      case 'timer':
        return new IconSpec('M12 22a9 9 0 1 0 0-18 9 9 0 0 0 0 18z M12 10v4l2 2 M9 2h6', false);
      case 'battery':
        return new IconSpec('M3 7h14a2 2 0 0 1 2 2v6a2 2 0 0 1-2 2H3a2 2 0 0 1-2-2V9a2 2 0 0 1 2-2z M22 11v2', false);
      case 'scan':
        return new IconSpec('M3 7V5a2 2 0 0 1 2-2h2 M17 3h2a2 2 0 0 1 2 2v2 M21 17v2a2 2 0 0 1-2 2h-2 M7 21H5a2 2 0 0 1-2-2v-2 M7 12h10', false);
      case 'checkCircle':
        return new IconSpec('M22 11.08V12a10 10 0 1 1-5.93-9.14 M22 4L12 14.01l-3-3', false);
      case 'alert':
        return new IconSpec('M10.29 3.86L1.82 18a2 2 0 0 0 1.71 3h16.94a2 2 0 0 0 1.71-3L13.71 3.86a2 2 0 0 0-3.42 0z M12 9v4 M12 17h.01', false);
      case 'info':
        return new IconSpec('M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20z M12 16v-4 M12 8h.01', false);
      case 'help':
        return new IconSpec('M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20z M9.09 9a3 3 0 0 1 5.83 1c0 2-3 3-3 3 M12 17h.01', false);
      case 'rocket':
        return new IconSpec('M4.5 16.5c-1.5 1.26-2 5-2 5s3.74-.5 5-2c.71-.84.7-2.13-.09-2.91a2.18 2.18 0 0 0-2.91-.09z M12 15l-3-3a22 22 0 0 1 2-3.95A12.88 12.88 0 0 1 22 2c0 2.72-.78 7.5-6 11a22.35 22.35 0 0 1-4 2z M9 12H4s.55-3.03 2-4c1.62-1.08 5 0 5 0 M12 15v5s3.03-.55 4-2c1.08-1.62 0-5 0-5', false);
      case 'crown':
        return new IconSpec('M3 6l4 4 5-7 5 7 4-4-2 13H5L3 6z', true);
      case 'cursor':
        return new IconSpec('M4 2l6.5 18 2.3-7.2 7.2-2.3L4 2z', true);
      case 'default':
        return new IconSpec('M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20z', false);
    }
    return new IconSpec('M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20z', false);
  }
}

@Component
export struct AppIcon {
  @Prop name: string = 'monitor';
  @Prop iconSize: number = 22;
  @Prop color: ResourceColor = '#FFFFFF';
  @Prop filled: boolean = false;
  @Prop strokeWidth: number = 1.8;

  build() {
    Shape() {
      Path()
        .commands(Icons.get(this.name).path)
        .fill(this.filled || Icons.get(this.name).filled ? this.color : Color.Transparent)
        .stroke(this.filled || Icons.get(this.name).filled ? Color.Transparent : this.color)
        // ArkUI converts this length from vp to px *and* applies the shape
        // viewport scale, so divide by density to keep the 24-unit stroke ratio.
        .strokeWidth(this.strokeWidth / vp2px(1))
        .strokeLineCap(LineCapStyle.Round)
        .strokeLineJoin(LineJoinStyle.Round)
    }
    // Path data uses the SVG convention where coordinates are physical pixels.
    // Declaring the viewport in px-true vp makes the glyph render at iconSize vp
    // instead of collapsing to 24 physical pixels on a high-density screen.
    .viewPort({ x: 0, y: 0, width: px2vp(24), height: px2vp(24) })
    .width(this.iconSize)
    .height(this.iconSize)
  }
}
