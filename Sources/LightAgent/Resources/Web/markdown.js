// Read math before Markdown processes escapes, emphasis, links, or line breaks.
// In particular, \[...\], subscript pairs and the \\ in matrices must survive.
(function (root) {
  "use strict";
  const isNode = typeof module === "object" && module.exports;
  const katex = isNode ? require("./vendor/katex.min.js") : root.katex;
  const markdownit = isNode ? require("./vendor/markdown-it.min.js") : root.markdownit;
  const md = markdownit({ html: false, linkify: false, breaks: true, typographer: false });
  const escape = md.utils.escapeHtml;
  const environments = /^\\begin\{((?:align|equation|gather|alignat|multline)\*?|aligned|alignedat|gathered|cases|[pbBvV]?matrix|array|split|smallmatrix|CD)\}/;

  function opener(source, pos) {
    if (source[pos] === "$") {
      return source[pos + 1] === "$"
        ? { start: "$$", end: "$$", display: true }
        : { start: "$", end: "$", display: false };
    }
    if (source[pos] !== "\\") return null;
    if (source[pos + 1] === "[") return { start: "\\[", end: "\\]", display: true };
    if (source[pos + 1] === "(") return { start: "\\(", end: "\\)", display: false };
    if (source[pos + 1] !== "b") return null;
    const m = environments.exec(source.slice(pos, pos + 44));
    return m && { start: m[0], end: `\\end{${m[1]}}`, display: true, bare: true };
  }

  function closingAt(source, pos, limit, pair) {
    const start = pos + pair.start.length;
    const max = Math.min(limit, start + 32768);
    for (let i = start; i < max; ++i) {
      if (pair.start === "$" && source[i] === "\n") return -1;
      if (source.startsWith(pair.end, i) && i + pair.end.length <= limit) {
        if (pair.start === "$") {
          // "$15 and $20" is prose. Preserve the common "$ x^2 $" spelling.
          if (/\d/.test(source[i + 1] || "") || i === start) return -1;
          if (/\s/.test(source[start]) !== /\s/.test(source[i - 1])) return -1;
          // In Chinese a price and the next formula may have no space between them.
          // Leave the second dollar available as an opener in "$10，代入$x$".
          if (/\d/.test(source[start]) && /^\d[\d,.]*(?:[，、。！？；：]|\s+[a-zA-Z]{2,}\b|[\u4e00-\u9fff])/.test(source.slice(start, i)) &&
              /[^\s，。！？；：、,.;:!?]/.test(source[i + 1] || "") && source[i + 1] !== "$") return -1;
          if (source[i + 1] === "$" && source[i + 2] !== "$" &&
              !source.slice(i + 2, max).split("\n", 1)[0].includes("$")) return -1;
        }
        return i;
      }
      if (source[i] === "\\") ++i;
    }
    return -1;
  }

  // Markdown splits table cells and unescapes \| before it runs inline rules.
  // Preserve both TeX norms (\|x\|) and literal bars (|x| or P(A|B)).
  // Keeping the same string length also preserves source offsets and code fences.
  md.core.ruler.before("block", "math_table_pipes", state => {
    if (!state.src.includes("|") || !/[-:]\s*\|\s*[:-]/.test(state.src)) return;
    const marker = ["\ue000", "\ue001", "\ue002"].find(ch => !state.src.includes(ch));
    if (!marker) return;
    state.env.pipeMarker = marker;
    state.src = state.src.replace(/^.*\|.*$/gm, line => {
      let protectedLine = "";
      let last = 0;
      for (let i = 0; i < line.length; ++i) {
        const pair = opener(line, i);
        if (!pair) {
          if (line[i] === "\\") ++i;
          continue;
        }
        const close = closingAt(line, i, line.length, pair);
        if (close < 0) continue;
        const end = close + pair.end.length;
        const formula = line.slice(i, end).replaceAll("|", marker);
        protectedLine += line.slice(last, i) + formula;
        last = end;
        i = end - 1;
      }
      return protectedLine + line.slice(last);
    });
  });
  md.core.ruler.after("block", "restore_math_table_pipes", state => {
    const marker = state.env.pipeMarker;
    if (!marker) return;
    for (const token of state.tokens) {
      token.content = token.content.replaceAll(marker, "|");
      token.info = token.info.replaceAll(marker, "|");
    }
  });

  function inline(state, silent) {
    const pos = state.pos;
    const pair = opener(state.src, pos);
    if (!pair) return false;
    const close = closingAt(state.src, pos, state.posMax, pair);
    if (close === -1) return false;
    const end = close + pair.end.length;
    const tex = pair.bare ? state.src.slice(pos, end) : state.src.slice(pos + pair.start.length, close);
    if (!tex.trim()) return false;
    if (!silent) {
      const token = state.push("math_inline", "span", 0);
      token.content = tex;
      token.meta = { display: pair.display, length: end - pos };
    }
    state.pos = end;
    return true;
  }

  function block(state, first, end, silent) {
    if (state.sCount[first] - state.blkIndent >= 4) return false;
    const firstPos = state.bMarks[first] + state.tShift[first];
    const pair = opener(state.src, firstPos);
    if (!pair?.display) return false;
    // getLines strips the current quote/list prefix and leaves TeX indentation alone.
    let last = first;
    while (last < end && state.eMarks[last] - firstPos <= 32768) {
      const offset = state.bMarks[last] + state.tShift[last];
      const line = state.src.slice(offset, state.eMarks[last]);
      if (line.includes(pair.end)) {
        const src = state.getLines(first, last + 1, state.blkIndent, false).trim();
        const close = closingAt(src, 0, src.length, pair);
        if (close !== -1) {
          const tail = src.slice(close + pair.end.length).trim();
          if (tail && !/^[,.;:!?，。；：！？]$/.test(tail)) return false;
          if (silent) return true;
          const token = state.push("math_block", "div", 0);
          token.map = [first, last + 1];
          token.content = pair.bare ? src.slice(0, close + pair.end.length) : src.slice(pair.start.length, close);
          token.meta = { tail };
          state.line = last + 1;
          return true;
        }
      }
      ++last;
    }
    return false;
  }

  function math(content, display, tail = "") {
    const raw = content.trim();
    let tex = raw;
    // KaTeX has no automatic multline breaking. Preserve the author's explicit rows.
    if (/^\\begin\{multline\*?\}/.test(tex)) {
      tex = tex.replace(/^\\begin\{multline\*?\}/, "\\begin{gathered}")
               .replace(/\\end\{multline\*?\}$/, "\\end{gathered}");
    }
    try {
      if (!tex || tex.length > 32768) throw new Error("empty or oversized math");
      const html = katex.renderToString(tex, {
        displayMode: display, output: "htmlAndMathml", trust: false,
        throwOnError: true, strict: "ignore", maxExpand: 800, maxSize: 32,
        macros: { "\\label": { tokens: [], numArgs: 1 },
                  "\\RR": "\\mathbb{R}", "\\NN": "\\mathbb{N}", "\\ZZ": "\\mathbb{Z}",
                  "\\CC": "\\mathbb{C}", "\\QQ": "\\mathbb{Q}" },
      });
      return `<span class="formula${display ? " display" : ""}" title="双击复制 LaTeX" data-tex="${escape(raw)}">${html}${escape(tail)}</span>`;
    } catch {
      return `<code class="math-source" title="LaTeX 原文">${escape(raw)}${escape(tail)}</code>`;
    }
  }

  md.inline.ruler.before("escape", "math_inline", inline);
  md.block.ruler.before("fence", "math_block", block, { alt: ["paragraph", "reference", "blockquote", "list"] });
  md.renderer.rules.math_inline = (t, i) => math(t[i].content, t[i].meta.display);
  md.renderer.rules.math_block = (t, i) => math(t[i].content, true, t[i].meta.tail) + "\n";
  md.renderer.rules.fence = (tokens, i) => {
    const t = tokens[i];
    const language = t.info.trim().split(/\s/)[0];
    if (/^(math|latex|tex|katex)$/i.test(language)) {
      const src = t.content.trim();
      const pair = opener(src, 0);
      if (pair && !pair.bare && closingAt(src, 0, src.length, pair) === src.length - pair.end.length) {
        return math(src.slice(pair.start.length, -pair.end.length), true);
      }
      return math(src, true);
    }
    return `<section class="code"><header><span>${escape(language)}</span><button class="copy-code" type="button">复制代码</button></header><pre><code>${escape(t.content)}</code></pre></section>\n`;
  };
  const selection = isNode ? require("./markdown-selection.js") : root.markdownSelection;
  const renderer = { render: source => md.render(source), ...selection(md) };
  if (isNode) module.exports = renderer;
  else root.chatMarkdown = renderer;
})(globalThis);
