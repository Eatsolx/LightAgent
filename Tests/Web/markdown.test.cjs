const { test } = require("node:test");
const assert = require("node:assert/strict");
const { render } = require("../../Sources/LightAgent/Resources/Web/markdown.js");
const raw = String.raw;

test("LaTeX is parsed before Markdown escapes and emphasis", () => {
  const examples = [
    [raw`面积 $S=\pi r^2$，周长 \(C=2\pi r\)。`, 2],
    [raw`**Proof:** $a_i b_j + x_* + y_1$`, 1],
    [raw`Use $ x + 1 $ here.`, 1],
    [raw`When $x$,$y$ are in $\RR$`, 3],
    [raw`$x$$y$ and $z$`, 3],
    [raw`$\text{price: }\$42$`, 1],
    [raw`售价 $10，再将$x=2$代入。`, 1],
    [raw`单独的式子：\[\sqrt{a^2+b^2}\]。`, 1],
    [raw`下式：
$$
\int_0^1 x^2\,dx = \frac{1}{3}
$$
下一行`, 1],
    [raw`矩阵
\[
\begin{bmatrix}
1 & 2 \\ 3 & 4
\end{bmatrix}
\]`, 1],
    [raw`\begin{align*}
a_1 &= b^2 \\
a_2 &= \sqrt{2}
\end{align*}`, 1],
    [raw`\begin{multline}a+b\\=c\end{multline}`, 1],
    [raw`\begin{equation}\label{eq:mass}E=mc^2\end{equation}`, 1],
    [raw`- 一个公式：$\sum_{n=1}^{\infty} n^{-2}$
- 另一个 \(e^{i\pi}+1=0\)`, 2],
    [raw`> \[
> x = \begin{cases}1 & x>0\\0 & x\le0\end{cases}
> \]`, 1],
    [raw`| 变量 | 公式 |
| --- | --- |
| $x$ | $\frac{1}{2}$ |`, 2],
    [raw`| 表达式 | $P(A|B)$ |
| --- | --- |
| $|x|$ | \(\lvert A \rvert\) |`, 3],
    ["```math\nx^2+y^2=z^2\n```", 1],
    ["```latex\n$$\\frac{\\partial f}{\\partial x}$$\n```", 1],
  ];
  for (const [text, count] of examples) {
    const html = render(text);
    assert.equal((html.match(/class="katex"/g) || []).length, count, text + " → " + html.slice(0, 90));
    assert.ok(!html.includes("math-source") && !html.includes("katex-error"), text);
    assert.ok(html.includes("<math"), "accessible MathML");
  }
});

test("math pipes and code in Markdown tables survive parsing", () => {
  const html = render("| 名称 | 表达式 |\n| --- | --- |\n| 绝对值 | $|x|$ |\n| 条件概率 | $P(A|B)$ |\n\n```js\nconst text = '$|x|$';\n```");
  assert.match(html, /data-tex="\|x\|"/);
  assert.match(html, /data-tex="P\(A\|B\)"/);
  assert.ok(html.includes("const text = '$|x|$';"));
  assert.equal((html.match(/<td>/g) || []).length, 4);
  const norms = render(raw`| 类型 | 定义 |
|---|---|
| 范数 | $\|x\|_2$ |`);
  assert.ok(norms.includes(raw`data-tex="\|x\|_2"`));
  assert.equal((norms.match(/<td>/g) || []).length, 2);
});

test("preserves code, currency, escaped and incomplete content while streaming", () => {
  for (const input of ["$15 and $20", "$15.25, $18.40", raw`cost \$x\$`, "`$x$`",
    "```swift\nlet x = \"$y$\"\n```", "    $$2+2$$", raw`incomplete \[x+y`, "a $y..."]) {
    assert.ok(!render(input).includes('class="katex"'), input);
  }
  assert.match(render(raw`$\unknownCommand{<unsafe>}$`), /class="math-source".+&lt;unsafe&gt;/);
  assert.match(render(raw`$x^2$`), /data-tex="x\^2"/);
  assert.match(render("售价 $10，代入$x=2$。"), /data-tex="x=2"/);
});

test("remote markup, scripts and unsafe TeX commands are inert", () => {
  const html = render(raw`<script>alert(1)</script>
<img src=x onerror=alert(1)>
![a](https://example.org/x)
[x](javascript:alert(1))
$\href{javascript:alert(1)}{evil}$
$\includegraphics{https://example.org/x}$`);
  assert.doesNotMatch(html, /<script|<img|href="javascript|<iframe|<object/i);
});
