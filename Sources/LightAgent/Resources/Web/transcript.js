(function () {
  "use strict";
  const messages = document.getElementById("messages");
  const activity = document.getElementById("activity");
  const phase = document.getElementById("phase");
  const earlier = document.getElementById("earlier");
  const bottom = document.getElementById("bottom");
  const send = data => window.webkit?.messageHandlers?.lightAgent?.postMessage(data);
  const copyIcon = `<svg viewBox="0 0 16 16"><rect x="5.4" y="5.3" width="8.6" height="9.1" rx="2"/><path d="M3 10.8c-.95-.2-1.4-.9-1.4-1.9V3.5c0-1.3.7-2 2-2h4.7c1.2 0 1.8.5 2.1 1.6"/></svg>`;
  const checkIcon = `<svg viewBox="0 0 16 16"><path d="m2.8 8.3 3.1 3.1L13 4.3"/></svg>`;
  const editIcon = `<svg viewBox="0 0 16 16"><path d="M2 14l.9-3.7 8.2-8.2a1.6 1.6 0 0 1 2.3 0l.5.5a1.6 1.6 0 0 1 0 2.3l-8.2 8.2L2 14ZM9.8 3.4l2.8 2.8"/></svg>`;
  const forkIcon = `<svg viewBox="0 0 16 16"><circle cx="4" cy="3" r="1.6"/><circle cx="12" cy="3" r="1.6"/><circle cx="4" cy="13" r="1.6"/><path d="M4 4.6v6.8m8-6.8v.6C12 9.4 4 6 4 10.7"/></svg>`;
  let current;
  let translation = false;
  let follow = true;
  let lastHeight = 0;
  let actionsEnabled;
  let editingID;

  function tool(className, title, icon) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = className;
    button.title = title;
    button.setAttribute("aria-label", title);
    button.innerHTML = icon;
    return button;
  }

  function updateTools(node) {
    if (!node.classList.contains("user")) return;
    node.classList.toggle("editing", node.dataset.id === editingID);
    const edit = node.querySelector(".edit-msg");
    edit.disabled = !actionsEnabled || node.hasReferences;
    edit.title = node.hasReferences ? "含 Agent 或技能引用，请在 OpenCode 中编辑" : translation ? "编辑原文" : "编辑消息";
    const fork = node.querySelector(".fork-msg");
    if (fork) fork.disabled = !actionsEnabled;
  }

  function makeRow(row) {
    const node = document.createElement("article");
    node.dataset.id = row.id;
    node.className = row.role;
    node.setAttribute("aria-label", { user: "我", assistant: "助手", notice: "提示" }[row.role]);
    node.innerHTML = '<div class="content"></div>';
    if (row.role !== "notice") {
      const tools = document.createElement("div");
      tools.className = "tools";
      tools.append(tool("copy-msg", "复制 Markdown 原文", copyIcon));
      if (row.role === "user") {
        tools.append(tool("edit-msg", translation ? "编辑原文" : "编辑消息", editIcon));
        if (translation) {
          const toggle = tool("toggle-source", "展开原文", "展开原文");
          toggle.setAttribute("aria-expanded", "false");
          toggle.hidden = true;
          tools.prepend(toggle);
        } else {
          tools.append(tool("fork-msg", "Fork · 从本轮回复后创建分支", forkIcon));
        }
      }
      node.append(tools);
    }
    write(node, row);
    return node;
  }

  // A new token can arrive between dragging a selection and pressing Copy.
  // Keep WebKit's live Range attached to unchanged nodes in that response.
  function patchSelection(parent, rendered) {
    let previous = parent.firstChild;
    for (const next of Array.from(rendered.childNodes)) {
      if (!previous) {
        parent.append(next);
        continue;
      }
      const sibling = previous.nextSibling;
      if (!previous.isEqualNode(next)) {
        if (previous.nodeType === Node.TEXT_NODE && next.nodeType === Node.TEXT_NODE) {
          const before = previous.data;
          const after = next.data;
          let prefix = 0;
          while (prefix < before.length && before[prefix] === after[prefix]) prefix++;
          previous.replaceData(prefix, before.length - prefix, after.slice(prefix));
        } else if (previous.cloneNode(false).isEqualNode(next.cloneNode(false))) {
          patchSelection(previous, next);
        } else {
          previous.replaceWith(next);
        }
      }
      previous = sibling;
    }
    while (previous) {
      const sibling = previous.nextSibling;
      previous.remove();
      previous = sibling;
    }
  }

  function write(node, row) {
    const box = node.firstChild;
    node.source = row.text;
    node.hasReferences = !!row.hasReferences;
    node.files = JSON.stringify(row.files);
    node.querySelector(".attachments")?.remove();
    if (row.role === "user" && row.files?.length) {
      const files = document.createElement("div");
      files.className = "attachments";
      for (const file of row.files) {
        const label = document.createElement("span");
        label.textContent = file.name;
        label.title = file.name;
        if (file.preview) {
          const image = document.createElement("img");
          image.src = "data:image/jpeg;base64," + file.preview;
          image.alt = file.name;
          label.prepend(image);
        } else {
          label.prepend("📎 ");
        }
        files.append(label);
      }
      box.after(files);
    }
    box.hidden = !row.text && !!row.files?.length;
    const copy = node.querySelector(".copy-msg");
    if (copy) copy.disabled = !row.text;
    updateTools(node);
    try {
      if (row.role === "notice") {
        box.textContent = row.text;
        return;
      }
      const html = window.chatMarkdown.render(row.text);
      const selection = window.getSelection();
      if (box.contains(selection.anchorNode) || box.contains(selection.focusNode)) {
        const template = document.createElement("template");
        template.innerHTML = html;
        patchSelection(box, template.content);
      } else {
        box.innerHTML = html;
      }
    } catch {
      // A rendering failure must never make a message disappear.
      box.textContent = row.text;
    }
  }

  function toBottom() {
    follow = true;
    window.scrollTo(0, document.documentElement.scrollHeight);
    bottom.hidden = true;
  }

  // Keep a short translation at the bottom. For a long one, show the
  // beginning of this pair instead of the end of the translated passage.
  function showLatest() {
    if (!translation) return toBottom();
    const last = messages.lastElementChild;
    const source = last?.classList.contains("user") ? last : last?.previousElementSibling;
    const top = source ? source.getBoundingClientRect().top + scrollY - 8 : 0;
    window.scrollTo(0, Math.max(0, top));
    updateFollow();
  }

  function updateFollow() {
    follow = document.documentElement.scrollHeight - innerHeight - scrollY < 38;
    bottom.hidden = follow;
  }

  function postHeight() {
    if (translation) {
      for (const node of messages.querySelectorAll("article.user:not(.expanded)")) {
        const toggle = node.querySelector(".toggle-source");
        const box = node.firstChild;
        const hidden = box.scrollHeight <= box.clientHeight + 1;
        if (toggle.hidden !== hidden) toggle.hidden = hidden;
      }
    }
    const height = Math.ceil(document.body.getBoundingClientRect().height);
    if (height === lastHeight) return;
    lastHeight = height;
    send({ type: "height", height, key: current });
  }

  window.updateTranscript = function (input) {
    const reset = input.key !== current;
    const nodes = messages.children;
    const unchanged = input.unchanged || 0;
    if (unchanged && (reset || unchanged > nodes.length)) {
      send({ type: "resync", key: input.key });
      return;
    }
    current = input.key;
    translation = !!input.translation;
    messages.classList.toggle("translation", translation);
    const toolsChanged = input.actionsEnabled !== actionsEnabled || input.editingID !== editingID;
    actionsEnabled = input.actionsEnabled;
    editingID = input.editingID;
    const stick = reset || follow || input.forceBottom;
    // A slow reply can replace a one-line progress notice above the reader.
    // Keep the first visible message at the same position in the window.
    const anchor = translation && !stick
      ? Array.prototype.find.call(nodes, node => node.getBoundingClientRect().bottom > 0)
      : nodes[0];
    const y = anchor?.getBoundingClientRect().top;
    if (reset) {
      messages.replaceChildren();
      lastHeight = 0;
    }
    earlier.hidden = !input.hasEarlier;
    earlier.disabled = input.loadingEarlier;
    earlier.textContent = input.loadingEarlier ? "正在载入…" : "载入更早的消息";
    // Only replace changed rows. Keep selection and horizontal scroll on prior answers.
    const old = new Map();
    for (let i = unchanged; i < nodes.length; i++) old.set(nodes[i].dataset.id, nodes[i]);
    input.rows.forEach((row, offset) => {
      const index = unchanged + offset;
      const existing = old.get(row.id);
      const node = existing || makeRow(row);
      if (existing && (existing.source !== row.text || existing.hasReferences !== !!row.hasReferences ||
          existing.files !== JSON.stringify(row.files))) write(node, row);
      if (node !== nodes[index]) messages.insertBefore(node, nodes[index] || null);
      old.delete(row.id);
    });
    old.forEach(node => node.remove());
    if (toolsChanged) messages.querySelectorAll("article.user").forEach(updateTools);
    activity.hidden = !input.waiting;
    phase.textContent = input.phase;
    if (!reset && anchor?.isConnected && nodes[0] !== anchor) {
      window.scrollBy(0, anchor.getBoundingClientRect().top - y);
    } else if (stick) {
      showLatest();
    }
    postHeight();
  };

  new ResizeObserver(() => {
    if (follow) showLatest();
    postHeight();
  }).observe(document.body);
  window.addEventListener("resize", () => {
    if (follow) showLatest();
    if (translation) {
      updateFollow();
      postHeight();
    }
  });
  window.addEventListener("scroll", updateFollow, { passive: true });
  earlier.onclick = () => send({ type: "earlier" });
  bottom.onclick = toBottom;

  // KaTeX has a visible layout and a second, accessible representation.
  // Send a selected equation once, as TeX, so the translation can render it.
  function readableText(range) {
    const formula = node => (node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement)?.closest(".formula");
    const start = formula(range.startContainer);
    const end = formula(range.endContainer);
    if (start) range.setStartBefore(start);
    if (end) range.setEndAfter(end);
    const fragment = range.cloneContents();
    const math = fragment.querySelectorAll(".formula");
    fragment.querySelectorAll(".tools,.code header").forEach(n => n.remove());
    fragment.querySelectorAll("p,li,article,tr,pre,br").forEach(n => n.after("\n"));
    for (const node of math) {
      const tex = node.dataset.tex;
      node.replaceWith(node.classList.contains("display") ? `\n\\[${tex}\\]\n` : `\\(${tex}\\)`);
    }
    return fragment.textContent.trim();
  }

  function selectionText(markdown) {
    const selection = window.getSelection();
    if (!selection?.rangeCount || selection.isCollapsed) return "";
    const selected = selection.getRangeAt(0);
    const parts = [];
    for (const article of messages.children) {
      const content = article.firstChild;
      if (!selected.intersectsNode(content)) continue;
      if (markdown && !article.classList.contains("notice")) {
        try {
          const text = window.chatMarkdown.selectedText(content, article.source, selected);
          if (text) parts.push(text);
          continue;
        } catch {
          // Keep selection usable if the renderer had to fall back to plain text.
        }
      }
      const range = selected.cloneRange();
      if (range.comparePoint(content, 0) === 0) range.setStart(content, 0);
      if (range.comparePoint(content, content.childNodes.length) === 0) {
        range.setEnd(content, content.childNodes.length);
      }
      const plain = readableText(range);
      if (plain) parts.push(plain);
    }
    return parts.join("\n\n");
  }

  window.selectionForTranslation = () => selectionText(false);
  window.copyMarkdownSelection = () => copy(selectionText(true));
  // WebKit's native context menu and accessibility Copy action go through
  // this event. Publish plain Markdown so a rich paste can't prefer KaTeX HTML.
  document.addEventListener("copy", event => {
    const text = selectionText(true);
    if (!text) return;
    event.preventDefault();
    if (event.clipboardData) event.clipboardData.setData("text/plain", text);
    else copy(text);
  });

  function copy(text, button) {
    if (!text) return;
    send({ type: "copy", text });
    if (!button || button.classList.contains("done")) return;
    button.classList.add("done");
    const label = button.innerHTML;
    button.innerHTML = button.classList.contains("copy-msg") ? checkIcon : "已复制";
    setTimeout(() => {
      button.classList.remove("done");
      button.innerHTML = label;
    }, 1250);
  }

  messages.addEventListener("click", event => {
    const button = event.target.closest("button");
    if (!button || button.disabled) return;
    const article = button.closest("article");
    if (button.classList.contains("copy-msg")) copy(article.source, button);
    if (button.classList.contains("copy-code")) copy(button.closest(".code").querySelector("pre code").textContent, button);
    if (button.classList.contains("edit-msg")) send({ type: "edit", id: article.dataset.id, key: current });
    if (button.classList.contains("fork-msg")) send({ type: "fork", id: article.dataset.id, key: current });
    if (button.classList.contains("toggle-source")) {
      const expanded = article.classList.toggle("expanded");
      button.textContent = button.title = expanded ? "收起原文" : "展开原文";
      button.setAttribute("aria-label", button.title);
      button.setAttribute("aria-expanded", String(expanded));
      // Expanding or collapsing an older selection must not jump to the
      // beginning of the conversation or down to a different selection.
      follow = false;
      article.scrollIntoView({ block: "start" });
      updateFollow();
      postHeight();
    }
  });
  messages.addEventListener("dblclick", event => {
    const formula = event.target.closest(".formula");
    if (formula) {
      copy(formula.dataset.tex);
      formula.title = "已复制 LaTeX";
      setTimeout(() => { formula.title = "双击复制 LaTeX"; }, 1250);
    }
  });
})();
