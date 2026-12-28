(() => {
  const scrollCore = globalThis.QiReaderScrollCore;
  if (!scrollCore) {
    throw new Error("QiReaderScrollCore is required before reader.js");
  }
  const ext = globalThis.QiReaderExt;
  if (!ext) {
    throw new Error("QiReaderExt is required before reader.js");
  }

  const sourceRanges = new WeakMap();
  const marker = "\u200B";
  const progressReportThrottleMs = 260;
  const progressFlushDelayMs = 140;
  const root = document.getElementById("reader-root");
  const state = {
    settings: null,
    currentChapterIndex: null,
    maxWindow: 7,
    requested: new Set(),
    lastProgressAt: 0,
    lastVisibleReport: null,
    scrollTimer: null,
    scrollIdleTimer: null,
    scrollActive: false,
    restoring: false,
    allowProgressReports: false
  };

  function post(type, payload = {}) {
    try {
      window.webkit?.messageHandlers?.qiReader?.postMessage({ type, ...payload });
    } catch (_) {}
  }

  function debugLog(event, payload = {}) {
    post("debugLog", { event, ...payload });
  }

  function clamp(value, min, max) {
    return Math.min(Math.max(value, min), max);
  }

  function cssPx(value) {
    const number = Number(value);
    return `${Number.isFinite(number) ? number : 0}px`;
  }

  function escapeAttr(value) {
    return String(value ?? "").replace(/[&<>"']/g, (ch) => ({
      "&": "&amp;",
      "<": "&lt;",
      ">": "&gt;",
      "\"": "&quot;",
      "'": "&#39;"
    }[ch]));
  }

  function applySettings(settings) {
    state.settings = settings;
    const doc = document.documentElement;
    let fontFace = document.getElementById("reader-font-face");
    if (!fontFace) {
      fontFace = document.createElement("style");
      fontFace.id = "reader-font-face";
      document.head.appendChild(fontFace);
    }
    const fontFaceCSS = String(settings.fontFaceCSS || "");
    if (fontFace.textContent !== fontFaceCSS) {
      fontFace.textContent = fontFaceCSS;
    }
    ext.applySettings(settings, document);
    const fontFamily = settings.fontFamily && settings.fontFamily !== "System"
      ? `"${String(settings.fontFamily).replace(/"/g, "")}", -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif`
      : "-apple-system, BlinkMacSystemFont, \"PingFang SC\", sans-serif";
    const fontSize = Number(settings.fontSize) || 18;
    const lineHeight = fontSize + (Number(settings.lineSpacing) || 0) + 4;
    const cssWeight = Math.round(clamp(400 + (Number(settings.fontWeight) || 0) * 500, 300, 760));

    doc.style.setProperty("--reader-font-family", fontFamily);
    doc.style.setProperty("--reader-font-size", cssPx(fontSize));
    doc.style.setProperty("--reader-font-weight", String(cssWeight));
    doc.style.setProperty("--reader-line-height", cssPx(lineHeight));
    doc.style.setProperty("--reader-paragraph-spacing", cssPx(Number(settings.paragraphSpacing) || 0));
    doc.style.setProperty("--reader-letter-spacing", cssPx(Number(settings.letterSpacing) || 0));
    doc.style.setProperty("--reader-text-indent", `${Number(settings.textIndent) || 0}em`);
    doc.style.setProperty("--reader-left-margin", cssPx(Number(settings.leftMargin) || 0));
    doc.style.setProperty("--reader-right-margin", cssPx(Number(settings.rightMargin) || 0));
    if (settings.fullScreen) {
      doc.style.setProperty("--reader-top-padding", "calc(env(safe-area-inset-top) + 18px)");
      doc.style.setProperty("--reader-bottom-padding", "calc(env(safe-area-inset-bottom) + 32px)");
    } else {
      doc.style.setProperty("--reader-top-padding", "18px");
      doc.style.setProperty("--reader-bottom-padding", "32px");
    }
    const hasBackgroundImage = Boolean(settings.hasBackgroundImage);
    const textHex = String(settings.textColorHex || "222222").replace(/[^0-9a-fA-F]/g, "");
    const textRGB = textHex.length >= 6
      ? [0, 2, 4].map((offset) => parseInt(textHex.slice(offset, offset + 2), 16)).join(", ")
      : "34, 34, 34";
    doc.style.setProperty("--reader-text-color", `#${settings.textColorHex || "222222"}`);
    // iOS 15 不支持 color-mix()，用 RGB 通道变量为半透明文字提供兼容回退。
    doc.style.setProperty("--reader-text-rgb", textRGB);
    doc.style.setProperty("--reader-background-color", hasBackgroundImage ? "transparent" : `#${settings.backgroundColorHex || "FFFFFF"}`);
    doc.style.setProperty("--reader-align", settings.textAlign || "justify");

    if (!hasBackgroundImage && settings.backgroundImageDataURL) {
      doc.style.setProperty("--reader-background-image", `url("${settings.backgroundImageDataURL}")`);
    } else {
      doc.style.removeProperty("--reader-background-image");
    }

    const dark = !!settings.isDarkMode;
    doc.style.setProperty("--reader-card-tint", dark ? "rgba(255, 255, 255, 0.06)" : "rgba(0, 0, 0, 0.06)");
    doc.style.setProperty("--reader-card-line", dark ? "rgba(255, 255, 255, 0.06)" : "rgba(0, 0, 0, 0.06)");
    doc.style.setProperty("--reader-muted", dark ? "rgba(255, 255, 255, 0.58)" : "rgba(0, 0, 0, 0.52)");
    doc.style.setProperty("--reader-faint", dark ? "rgba(255, 255, 255, 0.36)" : "rgba(0, 0, 0, 0.32)");
    doc.classList.toggle(
      "native-glass-cards",
      Boolean(settings.nativeGlassCommentCards && doc.classList.contains("reader-paged"))
    );
  }

  function chapterElements() {
    return Array.from(root.querySelectorAll(".chapter"));
  }

  function spacerElement(side) {
    return root.querySelector(`.chapter-spacer[data-side="${side}"]`);
  }

  function ensureSpacer(side) {
    let spacer = spacerElement(side);
    if (spacer) return spacer;
    spacer = document.createElement("div");
    spacer.className = "chapter-spacer";
    spacer.dataset.side = side;
    spacer.setAttribute("aria-hidden", "true");
    spacer.style.height = "0px";
    if (side === "top") {
      root.insertBefore(spacer, root.firstChild);
    } else {
      root.appendChild(spacer);
    }
    return spacer;
  }

  function spacerHeight(side) {
    return Number(spacerElement(side)?.dataset.height || 0) || 0;
  }

  function setSpacerHeight(side, height) {
    const spacer = ensureSpacer(side);
    const next = Math.max(0, Number(height) || 0);
    spacer.dataset.height = String(next);
    spacer.style.height = cssPx(next);
    debugLog("spacer", {
      side,
      height: next,
      scrollY: window.scrollY
    });
  }

  function adjustSpacerHeight(side, delta) {
    const amount = Number(delta) || 0;
    if (Math.abs(amount) < 0.5) return;
    setSpacerHeight(side, spacerHeight(side) + amount);
  }

  function insertBeforeBottomSpacer(chapter) {
    root.insertBefore(chapter, spacerElement("bottom"));
  }

  function insertAfterTopSpacer(chapter) {
    const spacer = ensureSpacer("top");
    root.insertBefore(chapter, spacer.nextSibling);
  }

  function chapterElement(index) {
    return root.querySelector(`.chapter[data-chapter-index="${index}"]`);
  }

  function sortedChapterIndices() {
    return chapterElements()
      .map((el) => Number(el.dataset.chapterIndex))
      .filter(Number.isFinite)
      .sort((a, b) => a - b);
  }

  function probeY() {
    return window.innerHeight * 0.3;
  }

  function probeX() {
    return Math.max(1, window.innerWidth / 2);
  }

  function captureViewportAnchor() {
    const y = probeY();
    let node = document.elementFromPoint(probeX(), y);
    let chapter = node?.closest?.(".chapter") || currentChapterByProbe()?.el;
    if (!chapter) return null;

    let paragraph = node?.closest?.(".para");
    if (paragraph && !chapter.contains(paragraph)) {
      paragraph = null;
    }
    const chapterBlock = node?.closest?.(".chapter-title, .chapter-title-html, .chapter-state");
    const stableBlock = chapterBlock && chapter.contains(chapterBlock) ? chapterBlock : null;

    if (!paragraph && !stableBlock) {
      paragraph = paragraphAtProbe(chapter);
    }

    const anchorElement = paragraph || stableBlock || chapter;
    return {
      chapterIndex: Number(chapter.dataset.chapterIndex),
      kind: anchorKind(anchorElement),
      paragraphIndex: paragraph ? Number(paragraph.dataset.paragraphIndex) : null,
      top: anchorElement.getBoundingClientRect().top
    };
  }

  function anchorKind(element) {
    if (element?.classList?.contains("para")) return "paragraph";
    if (element?.classList?.contains("chapter-title")) return "chapterTitle";
    if (element?.classList?.contains("chapter-title-html")) return "chapterTitleHTML";
    if (element?.classList?.contains("chapter-state")) return "chapterState";
    return "chapter";
  }

  function anchorElement(anchor) {
    if (!anchor || !Number.isFinite(anchor.chapterIndex)) return null;
    const chapter = chapterElement(anchor.chapterIndex);
    if (!chapter) return null;
    if (anchor.kind === "paragraph" && Number.isFinite(anchor.paragraphIndex)) {
      const paragraph = Array.from(chapter.querySelectorAll(".para"))
        .find((item) => Number(item.dataset.paragraphIndex) === anchor.paragraphIndex);
      if (paragraph) return paragraph;
    }
    if (anchor.kind === "chapterTitle") {
      const title = chapter.querySelector(".chapter-title");
      if (title) return title;
    }
    if (anchor.kind === "chapterTitleHTML") {
      const title = chapter.querySelector(".chapter-title-html");
      if (title) return title;
    }
    if (anchor.kind === "chapterState") {
      const state = chapter.querySelector(".chapter-state");
      if (state) return state;
    }
    return chapter;
  }

  function restoreViewportAnchor(anchor, reason = null) {
    const element = anchorElement(anchor);
    if (!element) return;
    const scrollingElement = document.scrollingElement;
    const adjustment = scrollCore.viewportAnchorAdjustment({
      anchorTop: anchor.top,
      currentTop: element.getBoundingClientRect().top,
      scrollTop: scrollingElement.scrollTop
    });
    if (adjustment.shouldRestore) {
      debugLog("anchor.restore", {
        chapterIndex: anchor.chapterIndex,
        kind: anchor.kind,
        paragraphIndex: anchor.paragraphIndex,
        reason,
        delta: adjustment.delta,
        scrollY: window.scrollY,
        targetScrollY: adjustment.targetScrollTop
      });
      scrollingElement.scrollTop = adjustment.targetScrollTop;
    }
  }

  function mutatePreservingViewport(mutation, reason = null) {
    const anchor = captureViewportAnchor();
    mutation(anchor);
    restoreViewportAnchor(anchor, reason);
  }

  function resolveImageURL(src, baseURL) {
    const trimmed = String(src || "").trim();
    if (!trimmed) return "";
    try {
      return baseURL ? new URL(trimmed, baseURL).href : new URL(trimmed, location.href).href;
    } catch (_) {
      return trimmed;
    }
  }

  function appendSourceText(parent, text, offset) {
    const node = document.createTextNode(text);
    sourceRanges.set(node, { start: offset, end: offset + text.length });
    parent.appendChild(node);
  }

  function appendHighlightedText(parent, text, baseOffset, highlight) {
    if (!text) return;
    if (!highlight) {
      appendSourceText(parent, text, Number(baseOffset) || 0);
      return;
    }
    ext.renderRun(document, parent, text, Number(baseOffset) || 0, highlight.tree, appendSourceText, highlight.context);
  }

  function appendTextWithImages(parent, text, payload, baseOffset = 0, highlight = null) {
    const pattern = /<img\b[^>]*>/gi;
    let cursor = 0;
    let match;
    while ((match = pattern.exec(text)) !== null) {
      if (match.index > cursor) {
        appendHighlightedText(parent, text.slice(cursor, match.index), baseOffset + cursor, highlight);
      }
      const tag = match[0];
      const template = document.createElement("template");
      template.innerHTML = tag;
      const sourceImage = template.content.querySelector("img");
      const rawSrc = sourceImage?.getAttribute("src") || sourceImage?.getAttribute("data-src") || "";
      const resolved = resolveImageURL(rawSrc, payload.imageBaseURL);
      if (resolved) {
        const img = document.createElement("img");
        img.className = "reader-img";
        img.loading = "eager";
        img.src = resolved;
        img.alt = sourceImage?.getAttribute("alt") || "";
        img.decoding = "async";
        const width = sourceImage?.getAttribute("width");
        const height = sourceImage?.getAttribute("height");
        if (width) img.setAttribute("width", width);
        if (height) img.setAttribute("height", height);
        const style = sourceImage?.getAttribute("style") || payload.imageStyle || "";
        if (style === "text" || style === "TEXT") {
          img.style.display = "inline-block";
          img.style.height = "auto";
          img.style.width = style === "TEXT" ? "1.5556em" : "1em";
          img.style.maxWidth = "none";
          img.style.margin = "0";
          img.classList.add("reader-text-image");
        } else if (String(style).toUpperCase() === "FULL") {
          img.style.width = "100%";
        }
        sourceRanges.set(img, { start: baseOffset + match.index, end: baseOffset + match.index + tag.length });
        parent.appendChild(img);
      } else {
        appendSourceText(parent, tag, baseOffset + match.index);
      }
      cursor = match.index + tag.length;
    }
    if (cursor < text.length) {
      appendHighlightedText(parent, text.slice(cursor), baseOffset + cursor, highlight);
    }
  }

  function createBubblePresentationNode(bubble) {
    const node = document.createElement("span");
    node.className = "comment-bubble";
    node.style.width = cssPx(bubble.width || 0);
    node.style.height = cssPx(bubble.height || 0);
    node.innerHTML = bubble.svg || "";

    if (bubble.countText) {
      const count = document.createElement("span");
      count.className = "bubble-count";
      count.textContent = bubble.countText;
      count.style.fontSize = cssPx(bubble.countFontSize || 10);
      count.style.left = `${50 + (Number(bubble.offsetXPercent) || 0)}%`;
      count.style.top = `${50 + (Number(bubble.offsetYPercent) || 0)}%`;
      if (bubble.countColorHex) {
        count.style.color = bubble.countColorHex.startsWith("#") ? bubble.countColorHex : `#${bubble.countColorHex}`;
      }
      node.appendChild(count);
    }
    return node;
  }

  function createHotReviewPresentationNode(info) {
    const node = document.createElement("span");
    node.className = "comment-card comment-glass-slot hot-review-card";
    node.dataset.cardKind = "hotReview";
    node.innerHTML = `
      <span class="hot-review-inner">
        <span class="hot-review-badge">${escapeAttr(info.badge || "热评")}</span>
        <span class="hot-review-text">${escapeAttr(info.content || "")}</span>
      </span>
    `;
    return node;
  }

  function createChapterEndBannerPresentationNode(info) {
    const node = document.createElement("span");
    node.className = "comment-card comment-glass-slot chapter-end-banner-card";
    node.dataset.cardKind = "chapterEndBanner";
    const trailing = info.trailingText ? `${info.trailingText} ›` : "查看评论 ›";
    node.innerHTML = `
      <span class="chapter-end-header">
        <span class="chapter-end-title">${escapeAttr(info.title || "本章讨论")}</span>
        <span class="chapter-end-count">${escapeAttr(trailing)}</span>
      </span>
    `;
    return node;
  }

  function createChapterEndCardPresentationNode(info) {
    const node = document.createElement("span");
    node.className = "comment-card comment-glass-slot chapter-end-card";
    node.dataset.cardKind = "chapterEndCard";
    const countText = info.countText ? `${info.countText} ›` : "查看评论 ›";
    let bodyHTML = "";
    if (info.items && info.items.length > 0) {
      bodyHTML = info.items.map((item) => `
        <span class="chapter-end-comment">
          <span class="chapter-end-name-row">
            <span class="chapter-end-name">${escapeAttr(item.userName || "")}</span>
            ${item.likeCount ? `<span class="chapter-end-like">♡ ${escapeAttr(item.likeCount)}</span>` : ""}
          </span>
          <span class="chapter-end-body">${escapeAttr(item.content || "")}</span>
        </span>
      `).join("");
    } else if (info.emptyMessage) {
      bodyHTML = `<span class="chapter-end-empty">${escapeAttr(info.emptyMessage)}</span>`;
    }
    node.innerHTML = `
      <span class="chapter-end-header">
        <span class="chapter-end-title">${escapeAttr(info.title || "本章说")}</span>
        <span class="chapter-end-count">${escapeAttr(countText)}</span>
      </span>
      ${bodyHTML}
    `;
    return node;
  }

  function createAuthorSayPresentationNode(info) {
    const node = document.createElement("span");
    node.className = "comment-card comment-glass-slot author-say-card";
    node.dataset.cardKind = "authorSay";
    const authorName = info.authorName
      ? `<span class="author-name">${escapeAttr(info.authorName)}</span>`
      : "";
    const expect = info.expectText
      ? `<span class="author-expect">
           ${info.expectLabel ? `<span class="author-expect-label">${escapeAttr(info.expectLabel)}</span>` : ""}
           <span class="author-expect-text">${escapeAttr(info.expectText)}</span>
         </span>`
      : "";
    node.innerHTML = `
      <span class="author-say-top">
        <span class="author-head">
          <span class="author-badge">${escapeAttr(info.title || "作家说")}</span>
          ${authorName}
        </span>
      </span>
      <span class="author-body">${escapeAttr(info.body || "")}</span>
      ${expect}
    `;
    return node;
  }

  function createCommentNode(comment, payload) {
    const node = document.createElement("span");
    node.className = "reader-comment";
    const presentation = comment.presentation;
    if (presentation && presentation.kind === "bubble" && presentation.bubble) {
      node.appendChild(createBubblePresentationNode(presentation.bubble));
    } else if (presentation && presentation.kind === "hotReview" && presentation.hotReview) {
      const card = createHotReviewPresentationNode(presentation.hotReview);
      card.dataset.commentIndex = String(comment.index);
      node.appendChild(card);
    } else if (presentation && presentation.kind === "chapterEndBanner" && presentation.chapterEndBanner) {
      const card = createChapterEndBannerPresentationNode(presentation.chapterEndBanner);
      card.dataset.commentIndex = String(comment.index);
      node.appendChild(card);
    } else if (presentation && presentation.kind === "chapterEndCard" && presentation.chapterEndCard) {
      const card = createChapterEndCardPresentationNode(presentation.chapterEndCard);
      card.dataset.commentIndex = String(comment.index);
      node.appendChild(card);
    } else if (presentation && presentation.kind === "authorSay" && presentation.authorSay) {
      const card = createAuthorSayPresentationNode(presentation.authorSay);
      card.dataset.commentIndex = String(comment.index);
      node.appendChild(card);
    } else {
      appendTextWithImages(node, comment.imageTag, payload);
    }
    if (comment.clickActionScript) {
      node.classList.add("comment-node");
      node.dataset.commentIndex = String(comment.index);
      node.dataset.hasAction = "1";
    }
    return node;
  }

  function renderParagraph(paragraphText, paragraphIndex, commentCursor, payload, totalTextLength, cumulativeStart, textLength, hits) {
    const context = { chapterIndex: Number(payload.chapterIndex), paragraphIndex };
    const commentCursorBefore = commentCursor.value;
    const build = () => buildParagraph(
      paragraphText, paragraphIndex, commentCursor, payload, totalTextLength, cumulativeStart, textLength, hits, context
    );
    const p = build();
    if (!ext.hasHooks()) return p;
    ext.decorateParagraph(p, context);
    if (paragraphIsIntact(p, paragraphText)) return p;
    // 用户钩子改动了正文文本节点：分页测量、阅读进度和朗读定位都依赖它们，回退为不带钩子的渲染。
    ext.report("integrity", `paragraph-${paragraphIndex}`, "钩子修改了正文文本，本段已按无钩子方式渲染");
    commentCursor.value = commentCursorBefore;
    return ext.withoutHooks(build);
  }

  /// 所有带源映射的节点必须按顺序无缝覆盖整段原文，且文本节点内容未被改写。
  function paragraphIsIntact(paragraph, paragraphText) {
    let expected = 0;
    let intact = true;
    const visit = (node) => {
      for (const child of node.childNodes) {
        if (!intact) return;
        const range = sourceRanges.get(child);
        if (range) {
          // 缺少段评数据的标记不会生成节点，允许只由标记组成的空隙。
          if (range.start < expected || paragraphText.slice(expected, range.start).replaceAll(marker, "") !== "") intact = false;
          else if (child.nodeType === Node.TEXT_NODE && child.data !== paragraphText.slice(range.start, range.end)) intact = false;
          expected = range.end;
        } else if (child.nodeType === Node.ELEMENT_NODE) {
          visit(child);
        }
      }
    };
    visit(paragraph);
    return intact && paragraphText.slice(expected).replaceAll(marker, "") === "";
  }

  function buildParagraph(paragraphText, paragraphIndex, commentCursor, payload, totalTextLength, cumulativeStart, textLength, hits, context) {
    const p = document.createElement("p");
    p.className = "para";
    p.dataset.paragraphIndex = String(paragraphIndex);
    p.dataset.textLength = String(textLength);
    p.dataset.rawLength = String(paragraphText.length);
    p.dataset.cumulativeStart = String(cumulativeStart);
    p.dataset.totalTextLength = String(totalTextLength);

    const highlight = hits && hits.length
      ? { tree: ext.buildTree(hits, paragraphText.length), context }
      : null;

    let cursor = 0;
    while (cursor <= paragraphText.length) {
      const markerIndex = paragraphText.indexOf(marker, cursor);
      const end = markerIndex === -1 ? paragraphText.length : markerIndex;
      if (end > cursor) {
        appendTextWithImages(
          p,
          paragraphText.slice(cursor, end),
          payload,
          cursor,
          highlight
        );
      }

      if (markerIndex === -1) {
        break;
      }

      const comment = payload.comments?.[commentCursor.value];
      commentCursor.value += 1;
      if (comment) {
        const node = createCommentNode(comment, payload);
        sourceRanges.set(node, { start: markerIndex, end: markerIndex + marker.length });
        p.appendChild(node);
      }
      cursor = markerIndex + marker.length;
    }

    if (p.querySelector(".comment-card")) {
      p.classList.add("has-block-card");
    } else if (p.querySelector(".reader-img") && !p.textContent.trim()) {
      p.classList.add("image-only");
    }
    return p;
  }

  function normalizedParagraphs(text) {
    const cleaned = String(text || "").replace(/\r\n/g, "\n").replace(/\r/g, "\n");
    const pieces = cleaned.split(/\n+/).map((line) => line.trim()).filter((line) => line.length > 0);
    return pieces.length ? pieces : [cleaned];
  }

  function renderChapter(payload) {
    const chapter = document.createElement("section");
    chapter.className = "chapter";
    chapter.dataset.chapterIndex = String(payload.chapterIndex);
    chapter.dataset.contentHash = payload.contentHash || "";

    // 标题与正文一起渲染：正文还没加载好（加载中 / 失败）时只显示状态，不先把标题画出来。
    if (payload.state !== "loaded") {
      const stateNode = document.createElement("div");
      stateNode.className = "chapter-state";
      stateNode.textContent = payload.state === "failed" ? (payload.text || "加载失败") : "加载中…";
      chapter.appendChild(stateNode);
      return chapter;
    }

    const titleNode = createChapterTitleNode(payload);
    if (titleNode) {
      chapter.appendChild(titleNode);
    }

    const body = document.createElement("div");
    body.className = "chapter-body";
    const paragraphs = normalizedParagraphs(payload.text);
    const totalTextLength = Math.max(1, paragraphs.reduce((sum, item) => sum + item.replaceAll(marker, "").length, 0));
    const commentCursor = { value: 0 };
    const hits = ext.matchParagraphs(paragraphs, { chapterIndex: Number(payload.chapterIndex) });
    let cumulative = 0;
    paragraphs.forEach((paragraph, index) => {
      const textLength = paragraph.replaceAll(marker, "").length;
      body.appendChild(renderParagraph(paragraph, index, commentCursor, payload, totalTextLength, cumulative, textLength, hits[index]));
      cumulative += textLength;
    });
    chapter.appendChild(body);
    ext.decorateChapter(chapter, { chapterIndex: Number(payload.chapterIndex) });
    return chapter;
  }

  function createChapterTitleNode(payload) {
    const titlePayload = payload.chapterTitle;
    if (titlePayload && titlePayload.isEnabled === false) {
      return null;
    }

    if (titlePayload?.isHTMLMode && titlePayload.html) {
      const title = document.createElement("div");
      title.className = "chapter-title-html";
      title.style.marginTop = cssPx(titlePayload.topSpacing);
      title.style.marginBottom = cssPx(titlePayload.bottomSpacing);

      const template = new DOMParser().parseFromString(titlePayload.html, "text/html");
      template.querySelectorAll("script, iframe, frame, object, embed, base, meta").forEach((node) => node.remove());
      template.querySelectorAll('img[loading="lazy" i]').forEach((image) => { image.loading = "eager"; });
      // Keep the template's html/body selectors and isolate its styles from chapter text.
      template.documentElement.inert = true;
      title.attachShadow({ mode: "open" }).append(template.documentElement);
      return title;
    }

    const title = document.createElement("h1");
    title.className = "chapter-title";
    title.textContent = payload.title || "";
    if (titlePayload) {
      title.style.marginTop = cssPx(titlePayload.topSpacing || 0);
      title.style.marginBottom = cssPx(titlePayload.bottomSpacing || 0);
    }
    return title;
  }

  const TITLE_ASSET_TIMEOUT_MS = 1200;

  /// 等 HTML 标题里的图片、背景图和字体就绪；章节必须已在文档中。超时后也会结束等待。
  function titleAssetsReady(chapter) {
    const shadow = chapter.querySelector(".chapter-title-html")?.shadowRoot;
    if (!shadow) return Promise.resolve();
    // 强制样式计算，让字体和背景图开始加载，也让下面的 getComputedStyle 拿到结果。
    chapter.getBoundingClientRect();
    const waits = [document.fonts.ready];
    shadow.querySelectorAll("img").forEach((image) => waits.push(image.decode().catch(() => {})));
    const backgrounds = new Set();
    shadow.querySelectorAll("*").forEach((element) => {
      for (const pseudo of [null, "::before", "::after"]) {
        const value = getComputedStyle(element, pseudo).backgroundImage;
        for (const match of value.matchAll(/url\(\s*["']?([^"')]+)["']?\s*\)/g)) backgrounds.add(match[1]);
      }
    });
    backgrounds.forEach((url) => {
      const image = new Image();
      image.src = url;
      waits.push(image.decode().catch(() => {}));
    });
    const timeout = new Promise((resolve) => setTimeout(resolve, TITLE_ASSET_TIMEOUT_MS));
    return Promise.race([Promise.all(waits), timeout]);
  }

  /// 标题与正文一体显示：首次出现的章节先占好位置但不可见，标题资源就绪后整章一起显示。
  /// 插入仍是同步的，滚动位置的保持逻辑不受影响。
  function revealWhenTitleReady(chapter) {
    if (!chapter.querySelector(".chapter-title-html")?.shadowRoot) return;
    chapter.classList.add("chapter-assets-pending");
    titleAssetsReady(chapter).then(() => chapter.classList.remove("chapter-assets-pending"));
  }

  /// 已经显示过正文的章节被重新渲染（如修改设置）时直接替换，不再隐藏等待，避免闪一下空白。
  function isShowingBody(chapter) {
    return !!chapter && !chapter.querySelector(".chapter-state") && !chapter.classList.contains("chapter-assets-pending");
  }

  function setInitial({ chapters, currentIndex, progress }) {
    state.restoring = true;
    state.allowProgressReports = false;
    state.scrollActive = false;
    const restoreTarget = progress || { chapterIndex: currentIndex, scrollRatio: 0 };
    root.replaceChildren();
    (chapters || []).sort((a, b) => a.chapterIndex - b.chapterIndex).forEach((payload) => {
      const chapter = renderChapter(payload);
      root.appendChild(chapter);
      revealWhenTitleReady(chapter);
    });
    state.currentChapterIndex = currentIndex;
    requestAnimationFrame(() => {
      restoreProgress(restoreTarget);
      trimWindow();
      requestAnimationFrame(() => {
        restoreProgress(restoreTarget);
        state.restoring = false;
        reportVisibleAndProgress(true, { includeProgress: false });
      });
    });
  }

  function upsertChapter({ payload, mode }) {
    if (!payload) return;
    mutatePreservingViewport((anchor) => {
      const existing = chapterElement(payload.chapterIndex);
      debugLog("upsert.start", {
        chapterIndex: payload.chapterIndex,
        mode,
        existing: existing ? 1 : 0,
        anchorChapterIndex: anchor?.chapterIndex,
        anchorKind: anchor?.kind,
        window: sortedChapterIndices().join(","),
        scrollY: window.scrollY
      });
      if (existing) {
        const chapter = renderChapter(payload);
        const wasShowingBody = isShowingBody(existing);
        existing.replaceWith(chapter);
        if (!wasShowingBody) revealWhenTitleReady(chapter);
      } else {
        const chapter = renderChapter(payload);
        const indices = sortedChapterIndices();
        const first = indices[0];

        if (mode === "prepend" || (Number.isFinite(first) && payload.chapterIndex < first)) {
          const firstChapter = chapterElements()[0];
          const firstTop = firstChapter?.getBoundingClientRect().top;
          insertAfterTopSpacer(chapter);
          if (firstChapter && Number.isFinite(firstTop) && spacerHeight("top") > 0) {
            adjustSpacerHeight("top", firstTop - firstChapter.getBoundingClientRect().top);
          }
        } else {
          const beforeHeight = document.body.scrollHeight;
          insertBeforeBottomSpacer(chapter);
          if (spacerHeight("bottom") > 0) {
            adjustSpacerHeight("bottom", beforeHeight - document.body.scrollHeight);
          }
        }
        revealWhenTitleReady(chapter);
      }
      requestWindowCompaction(anchor, existing ? null : mode);
      debugLog("upsert.end", {
        chapterIndex: payload.chapterIndex,
        mode,
        window: sortedChapterIndices().join(","),
        scrollY: window.scrollY
      });
    });
    reportVisibleAndProgress(true);
  }

  function refreshChapters({ chapters }) {
    mutatePreservingViewport(() => {
      (chapters || []).forEach((payload) => {
        const existing = chapterElement(payload.chapterIndex);
        if (existing) {
          const chapter = renderChapter(payload);
          const wasShowingBody = isShowingBody(existing);
          existing.replaceWith(chapter);
          if (!wasShowingBody) revealWhenTitleReady(chapter);
        }
      });
    });
    requestAnimationFrame(() => {
      reportVisibleAndProgress(true);
    });
  }

  function requestWindowCompaction(anchor = null, mode = null) {
    trimWindow(anchor, mode);
  }

  function removeFirstChapterPreservingGeometry(first) {
    const next = chapterElements().find((chapter) => chapter !== first);
    const nextTop = next?.getBoundingClientRect().top;
    const fallbackHeight = first.getBoundingClientRect().height;
    first.remove();
    if (next && Number.isFinite(nextTop)) {
      adjustSpacerHeight("top", nextTop - next.getBoundingClientRect().top);
    } else {
      adjustSpacerHeight("top", fallbackHeight);
    }
  }

  function removeLastChapterPreservingGeometry(last) {
    const beforeHeight = document.body.scrollHeight;
    const fallbackHeight = last.getBoundingClientRect().height;
    last.remove();
    const removedHeight = beforeHeight - document.body.scrollHeight;
    adjustSpacerHeight("bottom", Number.isFinite(removedHeight) && removedHeight > 0
      ? removedHeight
      : fallbackHeight);
  }

  function trimWindow(anchor = null, mode = null) {
    const activeAnchor = anchor || captureViewportAnchor();
    let chapters = chapterElements();
    while (chapters.length > state.maxWindow) {
      const current = Number.isFinite(activeAnchor?.chapterIndex)
        ? activeAnchor.chapterIndex
        : currentChapterByProbe()?.index ?? state.currentChapterIndex ?? Number(chapters[Math.floor(chapters.length / 2)]?.dataset.chapterIndex);
      const first = chapters[0];
      const last = chapters[chapters.length - 1];
      const removalSide = scrollCore.chooseTrimRemovalSide({
        firstIndex: first.dataset.chapterIndex,
        lastIndex: last.dataset.chapterIndex,
        anchorIndex: current,
        mode
      });
      const removing = removalSide === "first" ? first : last;
      debugLog("trim", {
        mode,
        anchorChapterIndex: activeAnchor?.chapterIndex,
        current,
        firstIndex: first.dataset.chapterIndex,
        lastIndex: last.dataset.chapterIndex,
        removalSide,
        removingIndex: removing.dataset.chapterIndex,
        window: chapters.map((chapter) => chapter.dataset.chapterIndex).join(","),
        scrollY: window.scrollY
      });

      if (removalSide === "first") {
        removeFirstChapterPreservingGeometry(first);
      } else {
        removeLastChapterPreservingGeometry(last);
      }
      chapters = chapterElements();
    }
    if (!anchor) {
      restoreViewportAnchor(activeAnchor);
    }
  }

  function currentChapterByProbe() {
    const y = probeY();
    let el = document.elementFromPoint(probeX(), y)?.closest?.(".chapter");
    if (!el) {
      el = chapterElements().find((chapter) => {
        const rect = chapter.getBoundingClientRect();
        return rect.top <= y && rect.bottom >= y;
      });
    }
    if (!el) {
      const beforeProbe = chapterElements().filter((chapter) => chapter.getBoundingClientRect().top <= y);
      el = beforeProbe[beforeProbe.length - 1] || chapterElements()[0];
    }
    if (!el) return null;
    return { el, index: Number(el.dataset.chapterIndex) };
  }

  function paragraphAtProbe(chapter) {
    const y = probeY();
    const paragraphs = Array.from(chapter.querySelectorAll(".para"));
    if (!paragraphs.length) return null;
    let candidate = paragraphs[0];
    for (const para of paragraphs) {
      if (para.getBoundingClientRect().top <= y) {
        candidate = para;
      } else {
        break;
      }
    }
    return candidate;
  }

  function currentProgress() {
    const current = currentChapterByProbe();
    if (!current) {
      return {
        chapterIndex: state.currentChapterIndex ?? 0,
        paragraphIndex: 0,
        utf16Offset: 0,
        textProgress: 0,
        scrollRatio: 0,
        contentHash: ""
      };
    }

    const chapter = current.el;
    const chapterTop = chapter.getBoundingClientRect().top + window.scrollY;
    const localScroll = Math.max(0, window.scrollY + probeY() - chapterTop);
    const scrollable = Math.max(1, chapter.offsetHeight - window.innerHeight * 0.7);
    const scrollRatio = clamp(localScroll / scrollable, 0, 1);
    const para = paragraphAtProbe(chapter);
    const paraIndex = Number(para?.dataset.paragraphIndex || 0);
    const paraLength = Math.max(1, Number(para?.dataset.textLength || 1));
    const paraRect = para?.getBoundingClientRect();
    const paraFraction = paraRect ? clamp((probeY() - paraRect.top) / Math.max(1, paraRect.height), 0, 1) : 0;
    const cumulativeStart = Number(para?.dataset.cumulativeStart || 0);
    const totalTextLength = Math.max(1, Number(para?.dataset.totalTextLength || 1));
    const utf16Offset = Math.round(paraLength * paraFraction);
    const textProgress = clamp((cumulativeStart + utf16Offset) / totalTextLength, 0, 1);

    return {
      chapterIndex: current.index,
      paragraphIndex: paraIndex,
      utf16Offset,
      textProgress,
      scrollRatio,
      contentHash: chapter.dataset.contentHash || ""
    };
  }

  function restoreProgress(progress) {
    if (!progress) return;
    const chapter = chapterElement(progress.chapterIndex);
    if (!chapter) return;

    const scrollRatio = Number(progress.scrollRatio);
    const scrollable = Math.max(1, chapter.offsetHeight - window.innerHeight * 0.7);
    const chapterTop = chapter.getBoundingClientRect().top + window.scrollY;
    const targetY = chapterTop + scrollable * clamp(scrollRatio || 0, 0, 1) - probeY();
    window.scrollTo({ top: Math.max(0, targetY), left: 0, behavior: "auto" });
  }

  function reportVisibleAndProgress(force = false, options = {}) {
    if (state.restoring && !force) return;
    const progress = currentProgress();
    const previousChapterIndex = state.currentChapterIndex;
    const chapterChanged = previousChapterIndex !== progress.chapterIndex;
    if (chapterChanged) {
      state.currentChapterIndex = progress.chapterIndex;
    }
    if (force || state.lastVisibleReport !== progress.chapterIndex) {
      state.lastVisibleReport = progress.chapterIndex;
      post("visibleChapter", { chapterIndex: progress.chapterIndex });
    }

    const now = Date.now();
    const includeProgress = options.includeProgress !== false && state.allowProgressReports && !state.restoring;
    const forceProgress = force || options.forceProgress === true;
    const shouldReportProgress = scrollCore.shouldReportProgress({
      includeProgress,
      chapterChanged,
      force: forceProgress,
      lastProgressAt: state.lastProgressAt,
      now,
      minDelay: progressReportThrottleMs
    });
    if (chapterChanged || force || forceProgress) {
      debugLog("report", {
        previousChapterIndex,
        chapterIndex: progress.chapterIndex,
        paragraphIndex: progress.paragraphIndex,
        textProgress: progress.textProgress,
        scrollRatio: progress.scrollRatio,
        force,
        forceProgress,
        allowProgressReports: state.allowProgressReports,
        restoring: state.restoring,
        includeProgress,
        progressDelay: state.lastProgressAt > 0 ? now - state.lastProgressAt : null,
        progressSent: shouldReportProgress,
        scrollY: window.scrollY
      });
    }
    if (shouldReportProgress) {
      state.lastProgressAt = now;
      post("progress", progress);
    }
  }

  function scheduleProgressFlush() {
    if (state.scrollIdleTimer) {
      window.clearTimeout(state.scrollIdleTimer);
    }
    state.scrollIdleTimer = window.setTimeout(() => {
      state.scrollIdleTimer = null;
      state.scrollActive = false;
      debugLog("progress.flush", {
        scrollY: window.scrollY,
        currentChapterIndex: state.currentChapterIndex
      });
      reportVisibleAndProgress(false, { forceProgress: true });
    }, progressFlushDelayMs);
  }

  function markUserScrollIntent() {
    state.allowProgressReports = true;
  }

  function maybeRequestMoreChapters() {
    const indices = sortedChapterIndices();
    if (!indices.length) return;

    const chapters = chapterElements();
    const firstChapter = chapters[0];
    const lastChapter = chapters[chapters.length - 1];
    const bottomDistance = lastChapter.getBoundingClientRect().bottom - window.innerHeight;
    if (bottomDistance < window.innerHeight * 2) {
      requestChapter(indices[indices.length - 1] + 1, "append");
    }
    const topDistance = firstChapter.getBoundingClientRect().top;
    if (topDistance > -window.innerHeight * 1.5) {
      requestChapter(indices[0] - 1, "prepend");
    }
  }

  function requestChapter(index, mode) {
    if (!Number.isFinite(index) || index < 0) return;
    const key = `${mode}:${index}`;
    if (state.requested.has(key) || chapterElement(index)) return;
    state.requested.add(key);
    debugLog("request", {
      chapterIndex: index,
      mode,
      window: sortedChapterIndices().join(","),
      scrollY: window.scrollY
    });
    post("requestChapter", { chapterIndex: index, mode });
  }

  function markChapterRequestFinished({ index, mode }) {
    state.requested.delete(`${mode}:${index}`);
    debugLog("request.finished", {
      chapterIndex: index,
      mode,
      window: sortedChapterIndices().join(","),
      scrollY: window.scrollY
    });
  }

  document.addEventListener("scroll", () => {
    state.scrollActive = true;
    scheduleProgressFlush();
    if (state.scrollTimer) return;
    state.scrollTimer = window.requestAnimationFrame(() => {
      state.scrollTimer = null;
      reportVisibleAndProgress(false);
      maybeRequestMoreChapters();
    });
  }, { passive: true });

  document.addEventListener("touchmove", markUserScrollIntent, { passive: true });
  document.addEventListener("wheel", markUserScrollIntent, { passive: true });
  document.addEventListener("keydown", (event) => {
    const scrollKeys = new Set(["ArrowUp", "ArrowDown", "PageUp", "PageDown", "Home", "End", " "]);
    if (scrollKeys.has(event.key)) {
      markUserScrollIntent();
    }
  });

  document.addEventListener("click", (event) => {
    if (document.documentElement.classList.contains("reader-paged")) return;
    const comment = event.target.closest?.(".comment-node");
    if (comment) {
      const chapter = comment.closest(".chapter");
      post("commentTap", {
        chapterIndex: Number(chapter?.dataset.chapterIndex),
        commentIndex: Number(comment.dataset.commentIndex),
        hasAction: comment.dataset.hasAction === "1"
      });
      event.preventDefault();
      event.stopPropagation();
      return;
    }
    post("tap", {});
  });

  /// 编辑器预览：单章渲染，不参与滚动窗口管理。
  function renderPreview(input) {
    ext.mode = "preview";
    applySettings(input.settings);
    ext.takeMatchCounts();
    root.replaceChildren(renderChapter(input.payload));
    const height = Math.ceil(root.getBoundingClientRect().height);
    const result = { height, matchCounts: ext.takeMatchCounts() };
    post("previewResult", result);
    return result;
  }

  window.QiReader = {
    applySettings,
    renderPreview,
    titleAssetsReady,
    setInitial,
    upsertChapter,
    refreshChapters,
    markChapterRequestFinished,
    renderChapter,
    normalizedParagraphs,
    sourceRange: (node) => sourceRanges.get(node)
  };

  ext.setReporter((error) => post("extError", error));
  post("ready", {});
})();
