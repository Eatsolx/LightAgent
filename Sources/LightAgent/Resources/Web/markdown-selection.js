// Keep the original spelling of Markdown. A DOM-to-Markdown converter loses
// details such as __ vs **, links, table alignment, escapes and TeX delimiters.
// Reparse only on Copy; streaming a reply never builds this index.
(function (root) {
  "use strict";

  function install(md) {
    // Each selectable leaf has exactly one corresponding parser token. In
    // particular, keep &amp; and \* separate from the surrounding plain text.
    md.core.ruler.before("text_join", "keep_escapes", state => {
      for (const block of state.tokens) {
        if (block.type !== "inline") continue;
        for (const token of block.children) {
          if (token.type === "text_special") token.type = "escaped_text";
        }
      }
    });
    const span = text => text ? `<span class="md-text">${md.utils.escapeHtml(text)}</span>` : "";
    md.renderer.rules.text = md.renderer.rules.escaped_text = (tokens, i) => span(tokens[i].content);
    // Never fetch a remote image, including a tracking pixel in a model reply.
    md.renderer.rules.image = (tokens, i) => span(tokens[i].content || "图片");

    function sourceMap(source) {
      const env = {};
      const tokens = md.parse(source, env);
      // markdown-it normalizes NUL before parsing. Both spellings occupy
      // one UTF-16 unit; keep original endings and characters for extraction.
      const normalized = source.replaceAll("\0", "\ufffd");
      const lines = normalized.split(/\r\n?|\n/);
      const starts = [0];
      for (const match of source.matchAll(/\r\n?|\n/g)) starts.push(match.index + match[0].length);
      const parts = [];
      const containers = [];
      let row;
      let tableHeader = false;
      let heading;

      // markdown-it gives line numbers for blocks. List / quote prefixes
      // are already stripped from their inner text, and table cells share a row.
      function bounds([first, end]) {
        return { start: starts[first], end: starts[end - 1] + lines[end - 1].length, first: parts.length };
      }

      function rowStart(first) {
        let line = lines[first];
        // A table can start in a list, a quote or a combination. Strip only
        // the prefixes recognized by the parser; a cell itself can say "1.".
        for (const container of containers) {
          if (container.type === "blockquote_open") {
            line = line.replace(/^[ \t]*>[ \t]?/, "");
          } else if (container.map[0] === first) {
            line = line.replace(/^[ \t]*(?:[-+*]|\d{1,9}[.)])[ \t]+/, "");
          }
        }
        return starts[first] + lines[first].length - line.length;
      }

      function locateCell(text) {
        const offsets = [];
        let pos = row.cursor;
        while (pos < row.end && /[\s|]/.test(source[pos])) pos++;
        for (const char of text.split("")) {
          offsets.push(pos);
          if (char === "|" && source.startsWith("\\|", pos)) pos++;
          if (normalized[pos++] !== char) throw new Error("Unmapped table cell");
        }
        offsets.push(pos);
        row.cursor = pos;
        return i => offsets[i];
      }

      function locateLines(text, first) {
        let local = 0;
        const offsets = text.split("\n").map((line, index) => {
          const full = lines[first + index];
          let column = full.lastIndexOf(line);
          let padding = 0;
          // A tab that straddles a block indentation boundary leaves up to
          // three virtual spaces. All of them refer to the same source tab.
          if (column < 0 && full.includes("\t")) {
            for (let n = 1; n <= 3 && line[n - 1] === " "; n++) {
              column = full.lastIndexOf("\t" + line.slice(n));
              if (column >= 0) { padding = n - 1; break; }
            }
          }
          if (column < 0) throw new Error("Unmapped source line");
          const offset = { local, start: starts[first + index] + column, padding };
          local += line.length + 1;
          return offset;
        });
        let index = 0;
        return i => {
          while (index > 0 && offsets[index].local > i) index--;
          while (index + 1 < offsets.length && offsets[index + 1].local <= i) index++;
          const offset = offsets[index];
          return offset.start + Math.max(0, i - offset.local - offset.padding);
        };
      }

      function inline(block) {
        const text = block.content;
        if (!text) return;
        const group = block.map ? bounds(heading ?? block.map) : row;
        const locate = block.map ? locateLines(text, block.map[0]) : locateCell(text);
        const wrappers = [];
        let pos = 0;
        let state;
        // Use the same parser for balanced link destinations, references,
        // images and code delimiters. Do not search for repeated visible words.
        function tokenEnd() {
          state ??= new md.inline.State(text, md, env, []);
          state.pos = pos;
          md.inline.skipToken(state);
          return state.pos;
        }
        for (const token of block.children) {
          if (token.nesting > 0) {
            const link = token.type === "link_open";
            const open = link ? text[pos] : token.markup;
            wrappers.push({ open, close: open, end: link ? tokenEnd() : undefined });
            pos += open.length;
            continue;
          }
          if (token.nesting < 0) {
            const pair = wrappers.pop();
            const end = pair.end ?? pos + token.markup.length;
            pair.close = text.slice(pos, end);
            pos = end;
            continue;
          }
          if (token.type === "softbreak" || token.type === "hardbreak") {
            pos = text.indexOf("\n", pos) + 1;
            while (/[ \t]/.test(text[pos])) pos++;
            continue;
          }
          if (token.type === "text" && !token.content) continue;
          let start = pos;
          let end = pos + token.content.length;
          let inner = wrappers.slice();
          let atom = false;
          switch (token.type) {
            case "math_inline": end = pos + token.meta.length; atom = true; break;
            case "escaped_text": end = pos + token.markup.length; atom = true; break;
            case "image": end = tokenEnd(); atom = true; break;
            case "code_inline": {
              const after = tokenEnd();
              const padding = (after - pos - token.content.length) / 2;
              start += padding;
              end = after - padding;
              inner.push({ open: text.slice(pos, start), close: text.slice(end, after) });
              pos = after;
              break;
            }
            default:
              // Autolinks can display decoded percent escapes and Unicode
              // domains. Keep the original, usable URL as one unit.
              if (wrappers.at(-1)?.open === "<") {
                end = wrappers.at(-1).end - 1;
                atom = true;
              } else if (!text.startsWith(token.content, pos)) {
                throw new Error("Unmapped text");
              }
          }
          const part = { start: locate(start), end: locate(end), atom, wrappers: inner, group };
          if (!atom) {
            part.length = token.content.length;
            // WebKit sees LF and literal | even for CRLF or a table's \|.
            if (part.end - part.start !== part.length) part.position = i => locate(start + i);
          }
          parts.push(part);
          pos = Math.max(pos, end);
        }
        group.last = parts.length - 1;
      }

      for (const block of tokens) {
        switch (block.type) {
          case "blockquote_open":
          case "list_item_open": containers.push(block); break;
          case "blockquote_close":
          case "list_item_close": containers.pop(); break;
          case "tr_open": {
            row = bounds(block.map);
            row.cursor = rowStart(block.map[0]);
            // A complete header selection includes the invisible alignment row.
            if (tableHeader) row.end = bounds([block.map[0], block.map[1] + 1]).end;
            break;
          }
          case "thead_open": tableHeader = true; break;
          case "thead_close": tableHeader = false; break;
          case "heading_open": heading = block.map; break;
          case "heading_close": heading = undefined; break;
          case "inline": inline(block); break;
          case "math_block":
          case "fence":
          case "code_block": {
            const group = bounds(block.map);
            group.last = parts.length;
            const part = { start: group.start, end: group.end, group, wrappers: [] };
            if (block.type === "math_block" || /^(math|latex|tex|katex)(\s|$)/i.test(block.info.trim())) {
              part.atom = true;
            } else {
              const fenced = block.type === "fence";
              const first = block.map[0] + Number(fenced);
              const code = block.content.replace(/\n$/, "");
              part.position = code ? locateLines(code, first) : () => starts[first] ?? group.end;
              part.length = code.length;
              if (fenced) {
                const last = block.map[1] - 1;
                const open = source.slice(group.start, part.position(0));
                const closingLine = source.slice(rowStart(last), group.end).trim();
                const closed = last >= first && closingLine.startsWith(block.markup) &&
                  !closingLine.replaceAll(block.markup[0], "");
                const close = closed
                  ? source.slice(starts[last - 1] + lines[last - 1].length, group.end)
                  : "\n" + block.markup;
                part.wrappers.push({ open, close });
              }
            }
            parts.push(part);
            break;
          }
        }
      }

      function extract(first, from, last, to) {
        const a = parts[first];
        const b = parts[last];
        const beginning = (a.atom || from === 0) && first === a.group.first;
        const ending = (b.atom || to >= (b.length ?? b.end - b.start)) && last === b.group.last;
        if (beginning && ending && first === 0 && last === parts.length - 1) return source;
        const wholeStart = beginning && (a.group !== b.group || ending);
        const wholeEnd = ending && (a.group !== b.group || beginning);
        const start = wholeStart ? a.group.start : a.atom ? a.start :
          a.position ? a.position(Math.min(from, a.length)) : a.start + from;
        const end = wholeEnd ? b.group.end : b.atom ? b.end :
          b.position ? b.position(Math.min(to, b.length)) : b.start + to;
        const prefix = wholeStart ? "" : a.wrappers.map(w => w.open).join("");
        const suffix = wholeEnd ? "" : b.wrappers.map(w => w.close).reverse().join("");
        return prefix + source.slice(start, end) + suffix;
      }
      return { parts, extract };
    }

    function selectedText(content, source, range) {
      if (!range.intersectsNode(content)) return "";
      if (range.comparePoint(content, 0) === 0 && range.comparePoint(content, content.childNodes.length) === 0) {
        return source;
      }
      const nodes = content.querySelectorAll(".md-text,.formula,code");
      const index = sourceMap(source);
      if (!nodes.length || index.parts.length !== nodes.length) throw new Error("Unexpected Markdown layout");
      let first, from, last, to;
      nodes.forEach((node, i) => {
        if (!range.intersectsNode(node)) return;
        const atom = index.parts[i].atom;
        const text = node.firstChild;
        if (text?.nodeType === Node.TEXT_NODE &&
            ((text === range.startContainer && range.startOffset === text.length) ||
             (text === range.endContainer && range.endOffset === 0))) return;
        // KaTeX contains MathML as well as visual HTML. Either represents
        // the same original equation, regardless of the selected glyph.
        const start = !atom && text === range.startContainer ? range.startOffset : 0;
        const end = !atom && text === range.endContainer ? range.endOffset : atom ? 1 : node.textContent.length;
        if (end <= start) return;
        if (first === undefined) { first = i; from = start; }
        last = i;
        to = end;
      });
      return first === undefined ? "" : index.extract(first, from, last, to);
    }
    return { sourceMap, selectedText };
  }
  if (typeof module === "object" && module.exports) module.exports = install;
  else root.markdownSelection = install;
})(globalThis);
