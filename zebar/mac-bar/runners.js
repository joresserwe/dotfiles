window.barRunners = (() => {
  const MAX_FRAMES = 20;
  const FRAME_HEIGHT = 64;
  const runcat = i => `https://cdn.jsdelivr.net/gh/Kyome22/menubar_runcat@master/resources/cat/png/${i}.png`;
  const parrot = path => `https://cdn.jsdelivr.net/gh/jmhobbs/cultofthepartyparrot.com@main/${path}.gif`;
  const range = (count, url) => Array.from({ length: count }, (_, i) => url(i));

  const party = (id, name, file) => ({ id, name, anim: parrot(`parrots/hd/${file}`) });
  const guest = (id, name, file) => ({ id, name, anim: parrot(`guests/hd/${file}`) });
  const emote = (id, name, emoteId) => ({ id, name, anim: `https://cdn.7tv.app/emote/${emoteId}/3x.webp` });
  const list = [
    { id: 'cat', name: '고양이', tint: true, frames: range(5, runcat) },
    guest('vibecat', '바이브냥', 'vibepartycat'),
    party('parrot', '파티 앵무새', 'parrot'),
    party('shuffle', '셔플 댄스', 'shuffleparrot'),
    party('twins', '쌍둥이', 'twinsparrot'),
    party('portal', '포털', 'portalblueparrot'),
    party('wfh', '재택근무', 'wfhparrot'),
    guest('stub', '꼬마 앵무새', 'stubparrot'),
    guest('nyan', '냥캣', 'nyanparrot'),
    guest('doge', '도지', 'dogeparrot'),
    guest('blob', '블롭', 'partyblob'),
    guest('blobcat', '블롭냥', 'partyblobcat'),
    guest('pear', '배', 'partypear'),
    emote('bongocat', '봉고캣', '01F73SYFT8000EAPG86BYDXPH4'),
    emote('nyancat', '원조 냥캣', '01FHVBJMC80005Q2VTPSMHZ35B'),
    emote('ghost', '핑크 유령', '01FNYTR6VR0001BCZZ99DVHX41'),
    emote('dino', '빨간 공룡', '01H5JYH2NG0006756FGXW8HC40'),
  ];
  const byId = Object.fromEntries(list.map(r => [r.id, r]));
  const loading = new Map();

  function opaqueBounds(canvas) {
    const { width, height } = canvas;
    const alpha = canvas.getContext('2d').getImageData(0, 0, width, height).data;
    let top = height, left = width, right = -1, bottom = -1;
    for (let y = 0; y < height; y++) {
      for (let x = 0; x < width; x++) {
        if (alpha[(y * width + x) * 4 + 3] > 8) {
          if (x < left) left = x;
          if (x > right) right = x;
          if (y < top) top = y;
          bottom = y;
        }
      }
    }
    return right < 0 ? null : { left, top, right, bottom };
  }

  async function decode(url) {
    if (!('ImageDecoder' in window)) return [url];
    // Zebar's service worker caches by URL alone and would answer this CORS
    // fetch with the <img> tag's opaque copy, so it gets its own cache key.
    const response = await fetch(url + (url.includes('?') ? '&' : '?') + 'decode');
    const decoder = new ImageDecoder({ data: await response.arrayBuffer(), type: response.headers.get('content-type') });
    const raw = [];
    try {
      await decoder.tracks.ready;
      const count = decoder.tracks.selectedTrack.frameCount;
      const step = Math.ceil(count / MAX_FRAMES);
      for (let i = 0; i < count; i += step) {
        const { image } = await decoder.decode({ frameIndex: i });
        const canvas = new OffscreenCanvas(image.displayWidth, image.displayHeight);
        canvas.getContext('2d').drawImage(image, 0, 0);
        image.close();
        raw.push(canvas);
      }
    } finally {
      decoder.close();
    }
    if (!raw.length) return [url];
    const box = raw.map(opaqueBounds).filter(Boolean).reduce((a, b) => ({
      left: Math.min(a.left, b.left), top: Math.min(a.top, b.top),
      right: Math.max(a.right, b.right), bottom: Math.max(a.bottom, b.bottom),
    }), { left: Infinity, top: Infinity, right: -1, bottom: -1 });
    if (box.right < 0) Object.assign(box, { left: 0, top: 0, right: raw[0].width - 1, bottom: raw[0].height - 1 });
    const width = box.right - box.left + 1, height = box.bottom - box.top + 1;
    const scale = Math.min(1, FRAME_HEIGHT / height);
    const scaledW = Math.max(1, Math.round(width * scale)), scaledH = Math.max(1, Math.round(height * scale));
    return Promise.all(raw.map(source => {
      const canvas = new OffscreenCanvas(scaledW, scaledH);
      canvas.getContext('2d').drawImage(source, box.left, box.top, width, height, 0, 0, scaledW, scaledH);
      source.width = source.height = 0;
      return canvas.convertToBlob({ type: 'image/png' }).then(blob => {
        canvas.width = canvas.height = 0;
        return URL.createObjectURL(blob);
      });
    }));
  }

  const get = id => byId[id] ?? byId.cat;
  function revokeList(urls) {
    if (!Array.isArray(urls)) return;
    for (const url of urls) {
      if (typeof url === 'string' && url.startsWith('blob:')) URL.revokeObjectURL(url);
    }
  }
  return {
    list,
    get,
    frames: id => get(id).frames ?? [get(id).anim],
    releaseUnused(keepId) {
      for (const r of list) {
        if (r.id === keepId || !r.anim) continue;
        if (r.frames) {
          revokeList(r.frames);
          delete r.frames;
        }
        loading.delete(r.id);
      }
    },
    load(id) {
      const runner = get(id);
      if (runner.frames) {
        if (!runner.preloaded && runner.frames[0] && !runner.frames[0].startsWith('blob:')) {
          runner.preloaded = runner.frames.map(url => Object.assign(new Image(), { src: url }));
        }
        return Promise.resolve(runner.frames);
      }
      if (!loading.has(runner.id)) {
        const task = decode(runner.anim).then(frames => {
          if (loading.get(runner.id) !== task) {
            revokeList(frames);
            return [runner.anim];
          }
          return (runner.frames = frames);
        }, () => {
          loading.delete(runner.id);
          return [runner.anim];
        });
        loading.set(runner.id, task);
      }
      return loading.get(runner.id);
    },
  };
})();
