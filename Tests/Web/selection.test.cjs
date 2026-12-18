const { test } = require("node:test");
const assert = require("node:assert/strict");
const { render, sourceMap } = require("../../Sources/LightAgent/Resources/Web/markdown.js");

// The first and last offsets have the same UTF-16 semantics as DOM Range.
function selection(source) {
  const { parts, extract } = sourceMap(source);
  const leaves = render(source).match(/class="md-text"|class="formula|<code\b/g) || [];
  assert.equal(parts.length, leaves.length, "one source entry per selectable leaf");
  function range(first, from = 0, last = first, to = parts[last].length ?? 1) {
    return extract(first, from, last, to);
  }
  assert.equal(range(0, 0, parts.length - 1), source, "full message must round-trip verbatim");
  return range;
}

test("partial selections keep the author's original emphasis, escapes, Unicode and links", () => {
  const range = selection("intro 😀 __原始文字__、[**链接**](https://example.org/a_(b) \"说明\") 和 ~~删除~~。");
  assert.equal(range(0, 6, 0, 8), "😀");
  assert.equal(range(1, 1, 1, 3), "__始文__");
  assert.equal(range(3), '[**链接**](https://example.org/a_(b) "说明")');
  assert.equal(range(1, 2, 3, 1), '__文字__、[**链**](https://example.org/a_(b) "说明")');
  assert.equal(range(5), "~~删除~~");
  const escaped = selection("A &amp; B \\*C\\* &#169; end");
  assert.equal(escaped(1), "&amp;");
  assert.equal(escaped(3, 0, 5), "\\*C\\*");
  assert.equal(escaped(7), "&#169;");
});

test("selection uses structural positions even if displayed text repeats", () => {
  const range = selection("word **word** [word](https://example.org/word) *word* word");
  assert.equal(range(1), "**word**");
  assert.equal(range(3), "[word](https://example.org/word)");
  assert.equal(range(5), "*word*");
  assert.equal(range(6, 1), "word");
});

test("normalized autolinks keep their original spelling without shifting subsequent selections", () => {
  for (const link of [
    "<https://xn--fiqs8s.example/path>", "<https://example.org/a%20b>",
    "<https://example.org/%E4%B8%AD>", "<user@example.org>",
  ]) {
    const range = selection(`前 ${link} 后 **重点**。`);
    assert.equal(range(1), link);
    assert.equal(range(1, 0, 3, 1), `${link} 后 **重**`);
    assert.equal(range(3), "**重点**");
  }
});

test("math keeps the exact delimiter and is copied only once, including an invalid equation", () => {
  const range = selection("可见 $ x_1 $ 和 \\(x_2\\)，$\\unknown{x}$。\n\n\\[\ny=2\n\\]\n\n结束");
  assert.equal(range(1), "$ x_1 $");
  assert.equal(range(3), "\\(x_2\\)");
  assert.equal(range(5), "$\\unknown{x}$");
  assert.equal(range(7), "\\[\ny=2\n\\]");
  assert.equal(range(0, 1, 3), "见 $ x_1 $ 和 \\(x_2\\)");
  assert.equal(selection("前\n\n```math\nx^2\n```\n\n后")(1), "```math\nx^2\n```");
});

test("headings, lists, quotes, paragraph breaks and original line endings survive", () => {
  const range = selection("## 标题\r\n\r\n- 一\r\n- 二\r\n\r\n> __引用__\r\n> 下行\r\n\r\n其他");
  assert.equal(range(0), "## 标题");
  assert.equal(range(1, 0, 2), "- 一\r\n- 二");
  assert.equal(range(3, 0, 4), "> __引用__\r\n> 下行");
  assert.equal(range(1, 0, 3, 1), "- 一\r\n- 二\r\n\r\n> __引__");
  assert.equal(selection("above\n\nheading\n=======\n\nafter")(1), "heading\n=======");
});

test("partial code retains backticks and fences but omits the Copy button", () => {
  const code = "```swift\nlet value = 1\nprint(value)\n```";
  const range = selection("Use ``a ` b`` here.\n\n" + code + "\n\nEnd");
  assert.equal(range(1), "``a ` b``");
  assert.equal(range(3), code);
  assert.equal(range(3, 4, 3, 9), "```swift\nvalue\n```");
  assert.equal(range(3, 14), "```swift\nprint(value)\n```");
  assert.equal(range(1, 4, 3, 9), "``b`` here.\n\n```swift\nlet value\n```");
  assert.equal(selection("a `a\r\nbc` z")(1, 2), "`bc`");
  const quoted = selection("> ```swift\r\n> let answer = 42\r\n> ```\r\n\r\nend");
  assert.equal(quoted(0, 4, 0, 10), "> ```swift\r\n> answer\r\n> ```");
  assert.equal(selection("~~~js\nvar x = 42")(0, 4, 0, 5), "~~~js\nx\n~~~");
});

test("complete table headers include their separators; cells preserve literal and math pipes", () => {
  const head = "| 名称 | 内容 |\n| :--- | ---: |";
  const row = "| $|x|$ | a\\|b |";
  const range = selection("前\n\n" + head + "\n" + row + "\n\n后");
  assert.equal(range(1, 0, 2), head);
  assert.equal(range(1, 0, 4), head + "\n" + row);
  assert.equal(range(3), "$|x|$");
  assert.equal(range(4), "a\\|b");
  assert.equal(range(4, 1, 4, 2), "\\|");
  assert.equal(range(4, 2, 4, 3), "b");
  const quoted = selection("> A | B\n> -- | --\n> **A** | $\\|x\\|$");
  assert.equal(quoted(2), "**A**");
  assert.equal(quoted(3), "$\\|x\\|$");
  const nested = selection("1. > | 1. A | B |\n   > | - | - |\n   > | C | **D** |");
  assert.equal(nested(0), "1. A");
  assert.equal(nested(3), "**D**");
  assert.equal(selection("> - | A | B |\n>   | - | - |\n>   | C | D |")(1), "B");
});

test("Markdown normalization keeps source positions and does not break unrelated selections", () => {
  for (const prefix of [">\t\t", "-\t\t", "- first\n\n\t\t"]) {
    const range = selection(`${prefix}bar\n\np **text**!`);
    const code = prefix.includes("first") ? 1 : 0;
    assert.equal(range(code, 2, code, 5), "bar");
    assert.equal(range(code + 2), "**text**");
  }
  assert.equal(selection("a\0b **c**")(0), "a\0b ");
  assert.equal(selection("| x\0 | y |\n| - | - |\n| A | B |")(0), "x\0");
});
