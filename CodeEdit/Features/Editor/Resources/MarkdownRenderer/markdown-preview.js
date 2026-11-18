/*
 * markdown-preview.js
 * CodeEditMD
 *
 * Markdown preview renderer. Runs inside a pooled WKWebView (or inline in an
 * exported HTML file) and is driven through `window.CodeEditPreview`.
 *
 * Rendering is incremental: the document is split into top-level blocks and
 * only blocks whose source changed are parsed, sanitized and replaced. Math and
 * code-highlighting output is cached, and KaTeX and the highlighter are loaded
 * only once a document actually contains math or code.
 */
(function () {
  "use strict";

  const settings = Object.assign(
    {
      assetBase: "codeedit-md-app://renderer/",
      resourceScheme: "codeedit-md-resource",
      standalone: false
    },
    window.CodeEditPreviewSettings || {}
  );

  const content = document.getElementById("content");
  const rendererStatus = document.getElementById("renderer-status");

  const PURIFY_OPTIONS = { ADD_ATTR: ["target", "rel"], ALLOW_DATA_ATTR: false };
  const MATH_PLACEHOLDER = /%%CEMATH([a-z0-9]+)%%/g;
  const MAX_HIGHLIGHT_LENGTH = 200000;
  const MAX_DEPENDENCY_RETRIES = 100;

  // ---------------------------------------------------------------------------
  // Utilities

  class LRUCache {
    constructor(limit) {
      this.limit = limit;
      this.map = new Map();
    }

    get(key) {
      if (!this.map.has(key)) {
        return undefined;
      }
      const value = this.map.get(key);
      this.map.delete(key);
      this.map.set(key, value);
      return value;
    }

    set(key, value) {
      this.map.delete(key);
      this.map.set(key, value);
      if (this.map.size > this.limit) {
        this.map.delete(this.map.keys().next().value);
      }
    }

    clear() {
      this.map.clear();
    }
  }

  const katexCache = new LRUCache(600);
  const highlightCache = new LRUCache(300);
  const lexCache = new LRUCache(2048);
  const blockForElement = new WeakMap();
  const scrollPositions = new Map();

  const state = {
    documentID: null,
    baseURL: null,
    useResourceScheme: true,
    linksKey: "",
    lexLinksKey: null,
    blocks: [],
    syncLine: null,
    insetTop: 0,
    pendingPayload: null,
    retryTimer: null,
    retryCount: 0
  };

  function hashString(value) {
    return hashNumber(value).toString(36);
  }

  function hashNumber(value) {
    let hash = 0x811c9dc5;
    for (let index = 0; index < value.length; index += 1) {
      hash ^= value.charCodeAt(index);
      hash = Math.imul(hash, 0x01000193);
    }
    return hash >>> 0;
  }

  function escapeHTML(value) {
    return value.replace(/[&<>"']/g, (character) => ({
      "&": "&amp;",
      "<": "&lt;",
      ">": "&gt;",
      "\"": "&quot;",
      "'": "&#39;"
    })[character]);
  }

  function post(message) {
    const handlers = window.webkit && window.webkit.messageHandlers;
    if (handlers && handlers.codeeditPreview) {
      handlers.codeeditPreview.postMessage(message);
    }
  }

  function setRendererStatus(message) {
    if (!rendererStatus) {
      return;
    }
    rendererStatus.hidden = !message;
    rendererStatus.textContent = message || "";
  }

  // ---------------------------------------------------------------------------
  // On-demand assets

  const assetLoads = new Map();

  function loadAsset(name) {
    if (assetLoads.has(name)) {
      return assetLoads.get(name);
    }

    const promise = new Promise((resolve) => {
      const isStylesheet = name.endsWith(".css");
      const element = document.createElement(isStylesheet ? "link" : "script");
      if (isStylesheet) {
        element.rel = "stylesheet";
        element.href = settings.assetBase + name;
      } else {
        element.src = settings.assetBase + name;
      }
      element.onload = () => resolve(true);
      element.onerror = () => resolve(false);
      document.head.appendChild(element);
    });

    assetLoads.set(name, promise);
    return promise;
  }

  function ensureKatex() {
    if (window.katex) {
      return Promise.resolve(true);
    }
    if (settings.standalone) {
      return Promise.resolve(false);
    }
    return Promise.all([loadAsset("katex.min.css"), loadAsset("katex.min.js")])
      .then(() => Boolean(window.katex));
  }

  function ensureHighlighter() {
    if (window.CodeEditHighlighter) {
      return Promise.resolve(true);
    }
    if (settings.standalone) {
      return Promise.resolve(false);
    }
    return loadAsset("markdown-highlight.js").then(() => Boolean(window.CodeEditHighlighter));
  }

  // ---------------------------------------------------------------------------
  // Math protection
  //
  // Math is replaced by placeholders before Markdown parsing so Markdown syntax
  // inside formulas (`_`, `*`, `\\`) is left alone. Placeholder IDs are derived
  // from the formula text, so editing one formula doesn't change the source
  // (and the cache key) of every block after it.

  const FENCE = / {0,3}(`{3,}|~{3,})/y;
  const BACKTICK_RUN = /`+/y;
  const MATH_ENVIRONMENT = /\\begin\{([A-Za-z]+\*?)\}/y;
  const INTERESTING = /[$\\`\n]/g;
  const MATH_SIGNALS = ["\\", "_", "^", "=", "+", "-", "*", "/", "<", ">", "|", "{", "}"];

  function isEscaped(source, index) {
    let slashes = 0;
    for (let position = index - 1; position >= 0 && source.charCodeAt(position) === 92; position -= 1) {
      slashes += 1;
    }
    return slashes % 2 === 1;
  }

  function findUnescaped(source, delimiter, from) {
    let index = from;
    while (index < source.length) {
      const match = source.indexOf(delimiter, index);
      if (match === -1) {
        return -1;
      }
      if (!isEscaped(source, match)) {
        return match;
      }
      index = match + delimiter.length;
    }
    return -1;
  }

  function findClosingDollar(source, from) {
    const lineEnd = source.indexOf("\n", from);
    const limit = lineEnd === -1 ? source.length : lineEnd;
    let index = from;
    while (index < limit) {
      const match = source.indexOf("$", index);
      if (match === -1 || match >= limit) {
        return -1;
      }
      if (!isEscaped(source, match)) {
        return match;
      }
      index = match + 1;
    }
    return -1;
  }

  function looksLikeInlineMath(value) {
    const text = value.trim();
    if (!text || text.includes("\n")) {
      return false;
    }
    return /^[A-Za-z][A-Za-z0-9]*$/.test(text)
      || /^[-+]?\d+(\.\d+)?$/.test(text)
      || MATH_SIGNALS.some((signal) => text.includes(signal));
  }

  function protectMath(markdown) {
    const parts = [];
    const segments = [];
    const items = new Map();
    const length = markdown.length;
    let flushed = 0;
    let protectedLength = 0;
    let codeFence = null;
    let index = 0;

    const emit = (start, end, source, display) => {
      const raw = markdown.slice(start, end);
      let id = hashString(raw) + (display ? "d" : "i");
      if (items.has(id) && items.get(id).raw !== raw) {
        let suffix = 1;
        while (items.has(id + "x" + suffix) && items.get(id + "x" + suffix).raw !== raw) {
          suffix += 1;
        }
        id = id + "x" + suffix;
      }
      items.set(id, { source, display, raw });

      const before = markdown.slice(flushed, start);
      parts.push(before);
      protectedLength += before.length;

      const placeholder = "%%CEMATH" + id + "%%";
      segments.push({
        protectedStart: protectedLength,
        protectedLength: placeholder.length,
        originalStart: start,
        originalLength: end - start
      });
      parts.push(placeholder);
      protectedLength += placeholder.length;
      flushed = end;
    };

    const advance = (from) => {
      if (from >= length) {
        return length;
      }
      if (from > 0 && markdown.charCodeAt(from - 1) === 10) {
        return from;
      }
      INTERESTING.lastIndex = from;
      const match = INTERESTING.exec(markdown);
      if (!match) {
        return length;
      }
      return match[0] === "\n" ? match.index + 1 : match.index;
    };

    while (index < length) {
      const atLineStart = index === 0 || markdown.charCodeAt(index - 1) === 10;
      if (atLineStart) {
        FENCE.lastIndex = index;
        const fence = FENCE.exec(markdown);
        if (fence) {
          const marker = fence[1];
          if (codeFence) {
            if (marker[0] === codeFence[0] && marker.length >= codeFence.length) {
              codeFence = null;
            }
          } else {
            codeFence = marker;
          }
          index = advance(FENCE.lastIndex);
          continue;
        }
      }

      if (codeFence) {
        const next = markdown.indexOf("\n", index);
        index = next === -1 ? length : next + 1;
        continue;
      }

      const character = markdown.charCodeAt(index);

      if (character === 96) { // `
        BACKTICK_RUN.lastIndex = index;
        const run = BACKTICK_RUN.exec(markdown)[0];
        const close = markdown.indexOf(run, index + run.length);
        index = advance(close === -1 ? index + run.length : close + run.length);
        continue;
      }

      if (character === 36 && !isEscaped(markdown, index)) { // $
        if (markdown.charCodeAt(index + 1) === 36) {
          const end = findUnescaped(markdown, "$$", index + 2);
          if (end !== -1) {
            emit(index, end + 2, markdown.slice(index + 2, end).trim(), true);
            index = advance(end + 2);
            continue;
          }
        } else if (markdown.charCodeAt(index + 1) !== 10) {
          const end = findClosingDollar(markdown, index + 1);
          if (end !== -1) {
            const source = markdown.slice(index + 1, end).trim();
            if (looksLikeInlineMath(source)) {
              emit(index, end + 1, source, false);
              index = advance(end + 1);
              continue;
            }
          }
        }
      }

      if (character === 92 && !isEscaped(markdown, index)) { // backslash
        const next = markdown[index + 1];
        if (next === "[" || next === "(") {
          const closer = next === "[" ? "\\]" : "\\)";
          const end = findUnescaped(markdown, closer, index + 2);
          if (end !== -1) {
            emit(index, end + 2, markdown.slice(index + 2, end).trim(), next === "[");
            index = advance(end + 2);
            continue;
          }
        }

        MATH_ENVIRONMENT.lastIndex = index;
        const environment = MATH_ENVIRONMENT.exec(markdown);
        if (environment) {
          const closing = "\\end{" + environment[1] + "}";
          const end = findUnescaped(markdown, closing, MATH_ENVIRONMENT.lastIndex);
          if (end !== -1) {
            const stop = end + closing.length;
            emit(index, stop, markdown.slice(index, stop).trim(), true);
            index = advance(stop);
            continue;
          }
        }
      }

      index = advance(index + 1);
    }

    parts.push(markdown.slice(flushed));
    return { text: parts.join(""), segments, items };
  }

  // Maps offsets in the protected text back to offsets in the original text.
  // Offsets must be requested in non-decreasing order.
  function createOffsetMapper(segments) {
    let index = 0;
    let delta = 0;
    return (offset) => {
      while (index < segments.length
        && segments[index].protectedStart + segments[index].protectedLength <= offset) {
        delta += segments[index].originalLength - segments[index].protectedLength;
        index += 1;
      }
      if (index < segments.length && segments[index].protectedStart <= offset) {
        return segments[index].originalStart;
      }
      return offset + delta;
    };
  }

  function computeLineStarts(text) {
    const starts = [0];
    for (let index = text.indexOf("\n"); index !== -1; index = text.indexOf("\n", index + 1)) {
      starts.push(index + 1);
    }
    return starts;
  }

  function lineIndexAt(starts, offset) {
    let low = 0;
    let high = starts.length - 1;
    while (low < high) {
      const middle = (low + high + 1) >> 1;
      if (starts[middle] <= offset) {
        low = middle;
      } else {
        high = middle - 1;
      }
    }
    return low;
  }

  // ---------------------------------------------------------------------------
  // Lexing
  //
  // marked's block lexer slices off the remaining source after every token.
  // JavaScriptCore copies those slices, which makes lexing quadratic in the
  // document size (about 9 s for a 300 KB note). Lexing small chunks split at
  // safe block boundaries keeps it linear, and unchanged chunks reuse their
  // tokens from the previous render.
  //
  // A boundary is the start of a non-indented line after a blank line, outside
  // fenced code and raw HTML blocks, that doesn't start a list item (a list
  // item there could continue a loose list). Boundaries are chosen from the
  // line content, so an edit only changes the chunk it is in.

  const LEX_CHUNK_MIN = 1024;
  const LEX_CHUNK_MAX = 8192;
  const FENCE_LINE = /^ {0,3}(`{3,}|~{3,})/;
  const FENCE_CLOSE_LINE = /^ {0,3}(`{3,}|~{3,})[ \t]*$/;
  const LIST_MARKER_LINE = /^(?:[-+*]|\d{1,9}[.)])(?:[ \t]|$)/;
  const RAW_HTML_LINE = /^ {0,3}<(script|pre|style|textarea)(?:[\s>]|$)/i;
  const LINK_DEFINITION_LINE = /^ {0,3}\[[^\]\n]+\]:/;

  function splitIntoChunks(text) {
    const chunks = [];
    const definitions = [];
    let chunkStart = 0;
    let fence = null;
    let rawHTMLEnd = null;
    let previousBlank = true;
    let lineStart = 0;

    while (lineStart <= text.length) {
      let lineEnd = text.indexOf("\n", lineStart);
      if (lineEnd === -1) {
        lineEnd = text.length;
      }
      const line = text.slice(lineStart, lineEnd);
      const blank = !/\S/.test(line);

      if (fence) {
        const close = FENCE_CLOSE_LINE.exec(line);
        if (close && close[1][0] === fence[0] && close[1].length >= fence.length) {
          fence = null;
        }
      } else if (rawHTMLEnd) {
        if (line.toLowerCase().includes(rawHTMLEnd)) {
          rawHTMLEnd = null;
        }
      } else {
        if (previousBlank && !blank && lineStart > chunkStart
          && line[0] !== " " && line[0] !== "\t" && !LIST_MARKER_LINE.test(line)) {
          const size = lineStart - chunkStart;
          if (size >= LEX_CHUNK_MAX || (size >= LEX_CHUNK_MIN && hashNumber(line.slice(0, 64)) % 4 === 0)) {
            chunks.push(text.slice(chunkStart, lineStart));
            chunkStart = lineStart;
          }
        }

        const open = FENCE_LINE.exec(line);
        if (open) {
          fence = open[1];
        } else {
          const lower = line.toLowerCase();
          const raw = RAW_HTML_LINE.exec(line);
          if (/^ {0,3}<!--/.test(line) && !line.includes("-->")) {
            rawHTMLEnd = "-->";
          } else if (raw && !lower.includes("</" + raw[1].toLowerCase())) {
            rawHTMLEnd = "</" + raw[1].toLowerCase();
          } else if (LINK_DEFINITION_LINE.test(line)) {
            definitions.push(line);
          }
        }
      }

      previousBlank = blank;
      if (lineEnd === text.length) {
        break;
      }
      lineStart = lineEnd + 1;
    }

    chunks.push(text.slice(chunkStart));
    return { chunks, definitions };
  }

  function lexDocument(text) {
    const { chunks, definitions } = splitIntoChunks(text);

    // Reference definitions apply to the whole document, so they are collected
    // up front and handed to every chunk's lexer.
    const links = definitions.length ? marked.lexer(definitions.join("\n\n")).links : {};
    const linksKey = JSON.stringify(links);
    if (linksKey !== state.lexLinksKey) {
      lexCache.clear();
      state.lexLinksKey = linksKey;
    }

    const tokens = [];
    for (const chunk of chunks) {
      let chunkTokens = lexCache.get(chunk);
      if (!chunkTokens) {
        const lexer = new marked.Lexer();
        Object.assign(lexer.tokens.links, links);
        chunkTokens = lexer.lex(chunk);
        lexCache.set(chunk, chunkTokens);
      }
      for (const token of chunkTokens) {
        tokens.push(token);
      }
    }

    return { tokens, linksKey, chunkCount: chunks.length };
  }

  // ---------------------------------------------------------------------------
  // Blocks

  // HTML blocks that open a container (e.g. `<details>` or `<div align=center>`)
  // are grouped with the Markdown that follows until the container is closed,
  // so the browser sees the whole container at once.
  const CONTAINER_TAG = /<(\/?)(details|div|section|article|aside|center|figure|table|blockquote|dl|ol|ul|nav|header|footer|main)\b[^>]*>/gi;

  function containerDepthDelta(raw) {
    let delta = 0;
    CONTAINER_TAG.lastIndex = 0;
    for (let match = CONTAINER_TAG.exec(raw); match; match = CONTAINER_TAG.exec(raw)) {
      if (match[0].endsWith("/>")) {
        continue;
      }
      delta += match[1] ? -1 : 1;
    }
    return delta;
  }

  function buildUnits(tokens, protectedMath, lineStarts, linksKey) {
    const text = protectedMath.text;
    const toOriginal = createOffsetMapper(protectedMath.segments);
    const units = [];
    let cursor = 0;
    let group = null;
    let depth = 0;

    const finish = (unit) => {
      const line = lineIndexAt(lineStarts, toOriginal(unit.start));
      const lastLine = lineIndexAt(lineStarts, toOriginal(Math.max(unit.start, unit.end - 1)));
      units.push({
        key: unit.raw + "\u0000" + linksKey,
        tokens: unit.tokens,
        line,
        lineCount: Math.max(1, lastLine - line + 1)
      });
    };

    for (const token of tokens) {
      const raw = token.raw || "";
      let start = raw ? text.indexOf(raw, cursor) : cursor;
      if (start === -1) {
        start = cursor;
      }
      const end = start + raw.length;
      cursor = end;

      if (group) {
        group.tokens.push(token);
        group.raw += raw;
        group.end = end;
        if (token.type === "html") {
          depth += containerDepthDelta(raw);
        }
        if (depth <= 0) {
          finish(group);
          group = null;
          depth = 0;
        }
        continue;
      }

      if (token.type === "space" || !raw) {
        continue;
      }

      const unit = { tokens: [token], raw, start, end };
      if (token.type === "html") {
        const delta = containerDepthDelta(raw);
        if (delta > 0) {
          group = unit;
          depth = delta;
          continue;
        }
      }
      finish(unit);
    }

    if (group) {
      finish(group);
    }
    return units;
  }

  function createBlock(unit, mathItems) {
    const element = document.createElement("div");
    element.className = "md-block";

    let html;
    try {
      html = marked.parser(unit.tokens);
    } catch (error) {
      html = "<pre>" + escapeHTML(unit.tokens.map((token) => token.raw || "").join("")) + "</pre>";
    }

    element.innerHTML = DOMPurify.sanitize(html, PURIFY_OPTIONS);
    decorateLinks(element);
    rewriteRelativeURLs(element);
    blockRemoteImages(element);
    insertMath(element, mathItems);
    if (window.CodeEditHighlighter) {
      element.querySelectorAll("pre > code").forEach(highlightCodeElement);
    }
    addCopyButtons(element);
    enableTaskBoxes(element);

    const block = { key: unit.key, element, line: unit.line, lineCount: unit.lineCount };
    blockForElement.set(element, block);
    return block;
  }

  function reconcile(units, mathItems) {
    const reusable = new Map();
    for (const block of state.blocks) {
      const list = reusable.get(block.key);
      if (list) {
        list.push(block);
      } else {
        reusable.set(block.key, [block]);
      }
    }

    const next = [];
    let rebuilt = 0;
    for (const unit of units) {
      const candidates = reusable.get(unit.key);
      let block = candidates && candidates.length ? candidates.shift() : null;
      if (!block) {
        block = createBlock(unit, mathItems);
        rebuilt += 1;
      }
      block.line = unit.line;
      block.lineCount = unit.lineCount;
      const line = String(unit.line);
      if (block.element.dataset.line !== line) {
        block.element.dataset.line = line;
      }
      next.push(block);
    }

    for (const list of reusable.values()) {
      for (const block of list) {
        block.element.remove();
      }
    }

    let previous = null;
    for (const block of next) {
      const expected = previous ? previous.nextSibling : content.firstChild;
      if (block.element !== expected) {
        content.insertBefore(block.element, expected);
      }
      previous = block.element;
    }

    state.blocks = next;
    return rebuilt;
  }

  function clearBlocks() {
    content.textContent = "";
    state.blocks = [];
  }

  // ---------------------------------------------------------------------------
  // Block post-processing

  function isAbsoluteURL(value) {
    return /^[a-z][a-z0-9+.-]*:/i.test(value);
  }

  function isRemoteURL(value) {
    return /^https?:\/\//i.test(value);
  }

  function toResourceURL(fileURLString) {
    return settings.resourceScheme + ":" + fileURLString.substring("file:".length);
  }

  // A Copy button on each code block (shown on hover, hidden when printing).
  function addCopyButtons(root) {
    root.querySelectorAll("pre").forEach((pre) => {
      if (pre.querySelector(":scope > .code-copy")) {
        return;
      }
      const button = document.createElement("button");
      button.type = "button";
      button.className = "code-copy";
      button.textContent = "Copy";
      button.setAttribute("aria-label", "Copy code");
      pre.appendChild(button);
    });
  }

  // Task boxes (`- [ ]`) can be ticked in the app; the click edits the note, which then re-renders the block.
  function enableTaskBoxes(root) {
    if (settings.standalone) {
      return;
    }
    root.querySelectorAll('input[type="checkbox"]').forEach((box, index) => {
      box.disabled = false;
      box.classList.add("task-toggle");
      box.dataset.taskIndex = String(index);
    });
  }

  function copyText(text) {
    const handlers = window.webkit && window.webkit.messageHandlers;
    if (handlers && handlers.codeeditPreview) {
      post({ type: "copy", text });
    } else if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(text).catch(() => {});
    } else {
      const area = document.createElement("textarea");
      area.value = text;
      document.body.appendChild(area);
      area.select();
      document.execCommand("copy");
      area.remove();
    }
  }

  function decorateLinks(root) {
    root.querySelectorAll("a[href]").forEach((anchor) => {
      const href = anchor.getAttribute("href") || "";
      if (href.startsWith("#")) {
        return;
      }
      anchor.target = "_blank";
      anchor.rel = "noopener noreferrer";
    });
  }

  function rewriteRelativeURLs(root) {
    const baseURL = state.baseURL;
    if (!baseURL) {
      return;
    }

    root.querySelectorAll("img[src]").forEach((image) => {
      const source = image.getAttribute("src");
      if (!source) {
        return;
      }

      let resolved;
      if (isAbsoluteURL(source)) {
        if (!/^file:/i.test(source)) {
          return;
        }
        resolved = source;
      } else {
        try {
          resolved = new URL(source, baseURL).href;
        } catch (error) {
          return;
        }
      }

      image.src = state.useResourceScheme && /^file:/i.test(resolved) ? toResourceURL(resolved) : resolved;
    });

    root.querySelectorAll("a[href]").forEach((anchor) => {
      const href = anchor.getAttribute("href");
      if (href && !href.startsWith("#") && !isAbsoluteURL(href)) {
        try {
          anchor.href = new URL(href, baseURL).href;
        } catch (error) {
          // Leave malformed links untouched.
        }
      }
    });
  }

  function blockRemoteImages(root) {
    root.querySelectorAll("img[src]").forEach((image) => {
      const source = image.getAttribute("src");
      if (!source || !isRemoteURL(source)) {
        return;
      }
      const placeholder = document.createElement("span");
      placeholder.className = "blocked-remote-resource";
      placeholder.textContent = "Remote image blocked: " + source;
      image.replaceWith(placeholder);
    });
  }

  function katexHTML(source, display) {
    const key = (display ? "D" : "I") + source;
    let html = katexCache.get(key);
    if (html === undefined) {
      try {
        html = window.katex.renderToString(source, {
          displayMode: display,
          throwOnError: false,
          strict: "ignore"
        });
      } catch (error) {
        html = escapeHTML(source);
      }
      katexCache.set(key, html);
    }
    return html;
  }

  function createMathElement(item) {
    const element = document.createElement(item.display ? "div" : "span");
    element.className = item.display ? "math-block" : "math-inline";
    if (window.katex) {
      element.innerHTML = katexHTML(item.source, item.display);
    } else {
      element.classList.add("math-pending");
      element.dataset.display = item.display ? "1" : "0";
      element.textContent = item.source;
    }
    return element;
  }

  function insertMath(root, items) {
    if (!items.size) {
      return;
    }

    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    const nodes = [];
    while (walker.nextNode()) {
      if (walker.currentNode.nodeValue.indexOf("%%CEMATH") !== -1) {
        nodes.push(walker.currentNode);
      }
    }

    for (const node of nodes) {
      const text = node.nodeValue;
      const fragment = document.createDocumentFragment();
      let last = 0;
      MATH_PLACEHOLDER.lastIndex = 0;
      for (let match = MATH_PLACEHOLDER.exec(text); match; match = MATH_PLACEHOLDER.exec(text)) {
        if (match.index > last) {
          fragment.appendChild(document.createTextNode(text.slice(last, match.index)));
        }
        const item = items.get(match[1]);
        fragment.appendChild(item ? createMathElement(item) : document.createTextNode(match[0]));
        last = match.index + match[0].length;
      }
      if (last < text.length) {
        fragment.appendChild(document.createTextNode(text.slice(last)));
      }
      node.parentNode.replaceChild(fragment, node);
    }

    // Placeholders can also end up in attributes, e.g. `![$x$](plot.png)`.
    root.querySelectorAll("[alt*='%%CEMATH'], [title*='%%CEMATH']").forEach((element) => {
      ["alt", "title"].forEach((name) => {
        const value = element.getAttribute(name);
        if (value && value.indexOf("%%CEMATH") !== -1) {
          element.setAttribute(name, value.replace(MATH_PLACEHOLDER, (match, id) => {
            const item = items.get(id);
            return item ? item.source : match;
          }));
        }
      });
    });
  }

  function renderPendingMath() {
    if (!window.katex) {
      return;
    }
    const pending = content.querySelectorAll(".math-pending");
    pending.forEach((element) => {
      const display = element.dataset.display === "1";
      element.innerHTML = katexHTML(element.textContent, display);
      element.classList.remove("math-pending");
      delete element.dataset.display;
    });
    if (pending.length) {
      resync();
    }
  }

  function highlightCodeElement(code) {
    if (code.dataset.highlighted) {
      return;
    }
    code.dataset.highlighted = "1";

    const language = (code.className.match(/(?:^|\s)language-([^\s]+)/) || [])[1];
    const text = code.textContent;
    if (!language || !window.CodeEditHighlighter || text.length > MAX_HIGHLIGHT_LENGTH) {
      return;
    }

    const key = language.toLowerCase() + "\u0000" + text;
    let html = highlightCache.get(key);
    if (html === undefined) {
      try {
        html = window.CodeEditHighlighter.highlight(text, language) || "";
      } catch (error) {
        html = "";
      }
      highlightCache.set(key, html);
    }
    if (html) {
      code.innerHTML = html;
    }
  }

  function highlightPendingCode() {
    content.querySelectorAll("pre > code:not([data-highlighted])").forEach(highlightCodeElement);
    resync();
  }

  function slugify(text) {
    return text
      .trim()
      .toLowerCase()
      .replace(/[^\p{L}\p{N}\s_-]/gu, "")
      .replace(/\s/g, "-");
  }

  function assignHeadingIDs() {
    const counts = new Map();
    content.querySelectorAll("h1, h2, h3, h4, h5, h6").forEach((heading) => {
      const slug = slugify(heading.textContent) || "section";
      const count = counts.get(slug) || 0;
      counts.set(slug, count + 1);
      const id = count ? slug + "-" + count : slug;
      if (heading.id !== id) {
        heading.id = id;
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Scrolling

  function rememberScrollPosition() {
    if (state.documentID === null) {
      return;
    }
    scrollPositions.delete(state.documentID);
    scrollPositions.set(state.documentID, window.scrollY);
    if (scrollPositions.size > 64) {
      scrollPositions.delete(scrollPositions.keys().next().value);
    }
  }

  function restoreScrollPosition(documentID) {
    const position = scrollPositions.get(documentID);
    window.scrollTo(0, typeof position === "number" ? position : 0);
  }

  function elementTop(element) {
    return element.getBoundingClientRect().top + window.scrollY;
  }

  // Scrolls so the given (fractional, zero-based) source line sits at the top
  // of the visible area. Positions between block starts are interpolated.
  function syncToLine(line) {
    state.syncLine = line;
    const blocks = state.blocks;
    if (!blocks.length || !(line > 0.001)) {
      window.scrollTo(0, 0);
      return;
    }

    let low = 0;
    let high = blocks.length - 1;
    let index = -1;
    while (low <= high) {
      const middle = (low + high) >> 1;
      if (blocks[middle].line <= line) {
        index = middle;
        low = middle + 1;
      } else {
        high = middle - 1;
      }
    }
    if (index === -1) {
      window.scrollTo(0, 0);
      return;
    }

    const block = blocks[index];
    const next = blocks[index + 1];
    const top = elementTop(block.element);
    const bottom = next ? elementTop(next.element) : top + block.element.offsetHeight;
    const endLine = next ? next.line : block.line + block.lineCount;
    const fraction = Math.min(1, Math.max(0, (line - block.line) / Math.max(1, endLine - block.line)));
    window.scrollTo(0, Math.max(0, top + fraction * (bottom - top) - state.insetTop));
  }

  let resyncFrame = 0;
  function resync() {
    if (state.syncLine === null || resyncFrame) {
      return;
    }
    resyncFrame = window.requestAnimationFrame(() => {
      resyncFrame = 0;
      if (state.syncLine !== null) {
        syncToLine(state.syncLine);
      }
    });
  }

  window.addEventListener("resize", resync);

  // Double-click a block to reveal its source line in the editor.
  content.addEventListener("dblclick", (event) => {
    const target = event.target instanceof Element ? event.target : event.target && event.target.parentElement;
    const element = target ? target.closest(".md-block") : null;
    const block = element ? blockForElement.get(element) : null;
    if (!block) {
      return;
    }
    const rect = element.getBoundingClientRect();
    const fraction = rect.height > 0 ? Math.min(1, Math.max(0, (event.clientY - rect.top) / rect.height)) : 0;
    const offset = Math.min(block.lineCount - 1, Math.floor(fraction * block.lineCount));
    post({ type: "reveal", line: block.line + offset });
  });

  // In-page links (`[Intro](#intro)`) scroll the preview instead of navigating.
  content.addEventListener("click", (event) => {
    const target = event.target instanceof Element ? event.target : null;
    const anchor = target ? target.closest("a[href^='#']") : null;
    if (!anchor) {
      return;
    }
    event.preventDefault();
    let id = anchor.getAttribute("href").slice(1);
    try {
      id = decodeURIComponent(id);
    } catch (error) {
      // Use the raw fragment.
    }
    const destination = document.getElementById(id);
    if (destination) {
      window.scrollTo(0, Math.max(0, elementTop(destination) - state.insetTop - 8));
    }
  });

  // Copy buttons and task boxes.
  content.addEventListener("click", (event) => {
    const target = event.target instanceof Element ? event.target : null;
    if (!target) {
      return;
    }
    const copyButton = target.closest(".code-copy");
    if (copyButton) {
      event.preventDefault();
      const pre = copyButton.parentElement;
      const code = pre ? pre.querySelector("code") : null;
      copyText(code ? code.textContent : "");
      copyButton.textContent = "Copied";
      setTimeout(() => {
        copyButton.textContent = "Copy";
      }, 1200);
      return;
    }
    if (target.matches("input.task-toggle")) {
      // The box changes when the note does.
      event.preventDefault();
      const element = target.closest(".md-block");
      const block = element ? blockForElement.get(element) : null;
      if (block) {
        post({
          type: "toggleTask",
          line: block.line,
          lineCount: block.lineCount,
          index: Number(target.dataset.taskIndex)
        });
      }
    }
  });

  // The mouse's back and forward buttons go back and forward between notes.
  window.addEventListener("mouseup", (event) => {
    if (event.button === 3 || event.button === 4) {
      event.preventDefault();
      post({ type: "navigateHistory", direction: event.button === 3 ? "back" : "forward" });
    }
  });

  // ---------------------------------------------------------------------------
  // Rendering

  function scheduleDependencyRetry() {
    state.retryCount += 1;
    if (state.retryCount >= MAX_DEPENDENCY_RETRIES) {
      const missing = [];
      if (!window.marked) {
        missing.push("marked");
      }
      if (!window.DOMPurify) {
        missing.push("DOMPurify");
      }
      setRendererStatus("Markdown preview could not load renderer assets: " + missing.join(", "));
      content.textContent = state.pendingPayload ? state.pendingPayload.markdown || "" : "";
      return;
    }

    setRendererStatus("Loading Markdown preview...");
    if (!state.retryTimer) {
      state.retryTimer = window.setTimeout(() => {
        state.retryTimer = null;
        if (state.pendingPayload) {
          render(state.pendingPayload);
        }
      }, 100);
    }
  }

  function render(payload) {
    state.pendingPayload = payload;
    if (!window.marked || !window.DOMPurify) {
      scheduleDependencyRetry();
      return;
    }
    state.retryCount = 0;
    state.pendingPayload = null;
    setRendererStatus(null);

    if (payload.colorScheme) {
      document.documentElement.dataset.colorScheme = payload.colorScheme;
    }

    const documentID = payload.docId === undefined ? null : payload.docId;
    const documentChanged = documentID !== state.documentID;
    if (documentChanged) {
      rememberScrollPosition();
      clearBlocks();
      state.documentID = documentID;
      state.syncLine = null;
    }

    const baseURL = payload.baseURL || null;
    const useResourceScheme = payload.useResourceScheme !== false;
    if (baseURL !== state.baseURL || useResourceScheme !== state.useResourceScheme) {
      clearBlocks();
      state.baseURL = baseURL;
      state.useResourceScheme = useResourceScheme;
    }

    const markdown = (payload.markdown || "").replace(/\r\n?/g, "\n");
    const timings = {};
    let phaseStart = performance.now();
    const phase = (name) => {
      const now = performance.now();
      timings[name] = now - phaseStart;
      phaseStart = now;
    };

    const protectedMath = protectMath(markdown);
    phase("protectMath");

    let lexed;
    try {
      lexed = lexDocument(protectedMath.text);
    } catch (error) {
      clearBlocks();
      content.textContent = markdown;
      setRendererStatus("Markdown preview could not parse this document.");
      return;
    }
    phase("lex");
    timings.chunks = lexed.chunkCount;

    const linksKey = lexed.linksKey;
    if (linksKey !== state.linksKey) {
      clearBlocks();
      state.linksKey = linksKey;
    }

    const units = buildUnits(lexed.tokens, protectedMath, computeLineStarts(markdown), linksKey);
    phase("units");
    timings.rebuilt = reconcile(units, protectedMath.items);
    phase("reconcile");
    assignHeadingIDs();
    phase("headings");
    state.timings = timings;

    if (content.querySelector(".math-pending")) {
      ensureKatex().then((ready) => {
        if (ready) {
          renderPendingMath();
        }
      });
    }

    if (!window.CodeEditHighlighter && content.querySelector("pre > code[class*='language-']")) {
      ensureHighlighter().then((ready) => {
        if (ready) {
          highlightPendingCode();
        }
      });
    }

    if (documentChanged) {
      restoreScrollPosition(documentID);
    } else if (state.syncLine !== null) {
      syncToLine(state.syncLine);
    }

    post({ type: "rendered", version: payload.version === undefined ? null : payload.version });
  }

  function setInsets(insets) {
    const top = Math.max(0, Number(insets && insets.top) || 0);
    const bottom = Math.max(0, Number(insets && insets.bottom) || 0);
    state.insetTop = top;
    document.documentElement.style.setProperty("--inset-top", top + "px");
    document.documentElement.style.setProperty("--inset-bottom", bottom + "px");
    resync();
  }

  window.CodeEditPreview = {
    render,
    syncToLine,
    setInsets,
    timings() {
      return state.timings || null;
    },
    setColorScheme(scheme) {
      document.documentElement.dataset.colorScheme = scheme;
    },
    reset() {
      rememberScrollPosition();
      clearBlocks();
      state.documentID = null;
      state.syncLine = null;
    }
  };

  // Kept for exported HTML files written by older builds.
  window.renderMarkdown = render;

  if (window.marked) {
    marked.use({ gfm: true, breaks: false });
  }

  post({ type: "ready" });
})();
