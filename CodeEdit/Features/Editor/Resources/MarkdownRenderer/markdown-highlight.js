/*
 * markdown-highlight.js
 * CodeEditMD
 *
 * A small, dependency-free syntax highlighter for fenced code blocks in the
 * Markdown preview. It is loaded on demand, the first time a document contains
 * a code block with a language, and exposes `window.CodeEditHighlighter`.
 *
 * It tokenizes comments, strings, numbers, keywords, literals, built-ins, types
 * and calls. That is deliberately simpler than a full grammar: it only has to
 * make code in notes readable.
 */
(function () {
  "use strict";

  function escapeHTML(value) {
    return value.replace(/[&<>"]/g, (character) => ({
      "&": "&amp;",
      "<": "&lt;",
      ">": "&gt;",
      "\"": "&quot;"
    })[character]);
  }

  function span(className, text) {
    return "<span class=\"hl-" + className + "\">" + escapeHTML(text) + "</span>";
  }

  function words(list) {
    return new Set(list.split(/\s+/).filter(Boolean));
  }

  function isWordCharacter(character) {
    return character !== undefined && /[\w$]/.test(character);
  }

  const IDENTIFIER = /[A-Za-z_$][\w$]*/y;
  const NUMBER = /(?:0[xX][\da-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|(?:\d[\d_]*(?:\.[\d_]*)?|\.\d[\d_]*)(?:[eE][+-]?\d+)?)[A-Za-z]*/y;
  const CAPITALIZED_TYPE = /^[A-Z][A-Za-z0-9_]*[a-z][A-Za-z0-9_]*$/;

  const languages = new Map();

  function define(names, spec) {
    names.split(/\s+/).forEach((name) => languages.set(name, spec));
  }

  const C_COMMENTS = { lineComments: ["//"], blockComment: ["/*", "*/"] };

  define("swift", Object.assign({}, C_COMMENTS, {
    strings: ["\"\"\"", "\""],
    keywords: words("actor any as associatedtype async await borrowing break case catch class consume consuming "
      + "continue convenience default defer deinit didSet do dynamic else enum extension fallthrough fileprivate "
      + "final for func get guard if import in indirect infix init inout internal is lazy let macro mutating "
      + "nonisolated nonmutating open operator optional override package postfix precedencegroup prefix private "
      + "protocol public repeat required rethrows return set some static struct subscript super switch throw "
      + "throws try typealias unowned var weak where while willSet"),
    literals: words("true false nil self Self"),
    extras: [[/[@#][A-Za-z_]\w*/y, "meta"]],
    capitalizedTypes: true
  }));

  define("python py py3 python3 ipython", {
    lineComments: ["#"],
    strings: ["\"\"\"", "'''", "\"", "'"],
    stringPrefix: /(?:[rR][bBfF]?|[bBfFuU][rR]?)(?=["'])/y,
    keywords: words("and as assert async await break case class continue def del elif else except finally for "
      + "from global if import in is lambda match nonlocal not or pass raise return try type while with yield"),
    literals: words("True False None self cls"),
    builtins: words("abs all any bool bytes callable chr classmethod dict dir divmod enumerate eval exec filter "
      + "float format frozenset getattr globals hasattr hash hex id input int isinstance issubclass iter len list "
      + "locals map max min next object oct open ord pow print property range repr reversed round set setattr "
      + "slice sorted staticmethod str sum super tuple vars zip"),
    extras: [[/@[A-Za-z_][\w.]*/y, "meta"]],
    capitalizedTypes: true
  });

  define("javascript js jsx mjs cjs typescript ts tsx mts cts", Object.assign({}, C_COMMENTS, {
    strings: ["`", "\"", "'"],
    keywords: words("abstract as async await break case catch class const constructor continue debugger declare "
      + "default delete do else enum export extends finally for from function get if implements import in infer "
      + "instanceof interface is keyof let module namespace new of override private protected public readonly "
      + "return satisfies set static super switch this throw try type typeof var void while with yield"),
    literals: words("true false null undefined NaN Infinity"),
    builtins: words("console window document globalThis Math JSON Object Array String Number Boolean BigInt "
      + "Promise Map Set WeakMap WeakSet Symbol Date RegExp Error require module exports process"),
    capitalizedTypes: true
  }));

  define("json jsonc json5 geojson webmanifest", Object.assign({}, C_COMMENTS, {
    strings: ["\""],
    literals: words("true false null"),
    jsonKeys: true
  }));

  const SHELL = {
    lineComments: ["#"],
    commentNeedsSpace: true,
    strings: ["\"", "'"],
    keywords: words("if then else elif fi for while until do done case esac in function return local export "
      + "source alias unalias unset readonly declare typeset set shift exit break continue select time trap "
      + "eval exec"),
    builtins: words("echo printf cd pwd ls cat grep egrep sed awk find xargs mkdir rmdir rm cp mv ln chmod "
      + "chown touch head tail sort uniq wc cut tr tee sudo git npm npx yarn pnpm node python python3 pip pip3 "
      + "brew curl wget make cmake swift swiftc xcodebuild xcrun open kill ps tar zip unzip gzip ssh scp rsync "
      + "docker kubectl conda"),
    extras: [[/\$(?:\{[^}\n]*\}|\([^)\n]*\)|[A-Za-z_]\w*|[0-9@#?$!*-])/y, "variable"]]
  };
  define("bash sh zsh shell console terminal fish ksh shellscript", SHELL);

  define("c h cpp c++ cc cxx hpp hh hxx objc objective-c objectivec m mm cuda cu metal", Object.assign({}, C_COMMENTS, {
    strings: ["\"", "'"],
    keywords: words("alignas alignof auto bool break case catch char class concept const constexpr const_cast "
      + "continue decltype default delete do double dynamic_cast else enum explicit extern float for friend goto "
      + "if inline int long mutable namespace new noexcept operator override private protected public register "
      + "reinterpret_cast requires restrict return short signed sizeof static static_cast struct switch template "
      + "this throw try typedef typename union unsigned using virtual void volatile while final id instancetype "
      + "self super nonatomic atomic strong weak copy assign readonly readwrite nullable nonnull kernel device "
      + "constant thread threadgroup __global__ __device__ __host__ __shared__"),
    literals: words("true false NULL nullptr nil YES NO"),
    extras: [[/#[ \t]*[A-Za-z_]+/y, "meta"], [/@[A-Za-z_]\w*/y, "meta"]],
    capitalizedTypes: true
  }));

  define("java kotlin kt kts scala groovy gradle dart csharp cs c#", Object.assign({}, C_COMMENTS, {
    strings: ["\"\"\"", "\"", "'"],
    keywords: words("abstract as assert async await base break by case catch class companion const constructor "
      + "continue data def default delegate do else enum event explicit extends external final finally fixed for "
      + "foreach fun get if implements implicit import in infix init inline inner interface internal is "
      + "lateinit late lock match mixin namespace native new object open operator out override package params "
      + "private protected public readonly ref required return sealed set static struct super suspend switch "
      + "synchronized tailrec this throw throws trait transient try typealias typeof using val var vararg "
      + "virtual void volatile when where while with yield"),
    literals: words("true false null"),
    extras: [[/@[A-Za-z_][\w.]*/y, "meta"]],
    capitalizedTypes: true
  }));

  define("go golang", Object.assign({}, C_COMMENTS, {
    strings: ["`", "\"", "'"],
    keywords: words("break case chan const continue default defer else fallthrough for func go goto if import "
      + "interface map package range return select struct switch type var"),
    literals: words("true false nil iota"),
    builtins: words("append cap clear close complex copy delete imag len make max min new panic print println "
      + "real recover any bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune "
      + "string uint uint8 uint16 uint32 uint64 uintptr")
  }));

  define("rust rs", Object.assign({}, C_COMMENTS, {
    strings: ["\""],
    charLiteral: /'(?:\\(?:x[0-9a-fA-F]{2}|u\{[0-9a-fA-F]+\}|.)|[^\\'\n])'/y,
    keywords: words("as async await break const continue crate dyn else enum extern fn for if impl in let loop "
      + "match mod move mut pub ref return static struct super trait type union unsafe use where while"),
    literals: words("true false self Self None Some Ok Err"),
    builtins: words("i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str String Vec "
      + "Option Result Box"),
    extras: [[/#!?\[[^\]\n]*\]/y, "meta"], [/'[A-Za-z_]\w*/y, "meta"], [/[A-Za-z_]\w*!/y, "function"]],
    capitalizedTypes: true
  }));

  define("ruby rb", {
    lineComments: ["#"],
    strings: ["\"", "'"],
    keywords: words("alias and begin BEGIN break case class def defined? do else elsif end END ensure extend for "
      + "if in include module next not or private protected public raise redo require require_relative rescue "
      + "retry return then undef unless until when while yield attr_accessor attr_reader attr_writer lambda proc"),
    literals: words("true false nil self"),
    extras: [[/[@$][A-Za-z_]\w*/y, "variable"], [/:[A-Za-z_]\w*[?!]?/y, "string"]],
    capitalizedTypes: true
  });

  define("sql mysql postgres postgresql psql sqlite plsql tsql", {
    lineComments: ["--"],
    blockComment: ["/*", "*/"],
    strings: ["'", "\""],
    caseInsensitive: true,
    keywords: words("add all alter and any as asc begin between by cascade case check column commit constraint "
      + "create cross database default delete desc distinct drop else end exists foreign from full group having "
      + "if in index inner insert intersect into is join key left like limit not null offset on or order outer "
      + "over partition primary recursive references replace returning right rollback select set table then to "
      + "transaction trigger truncate union unique update using values view when where window with"),
    literals: words("true false null"),
    builtins: words("count sum avg min max coalesce cast now int integer varchar text boolean serial bigint "
      + "float real numeric date timestamp json jsonb")
  });

  define("yaml yml", {
    lineComments: ["#"],
    commentNeedsSpace: true,
    strings: ["\"", "'"],
    literals: words("true false null yes no on off True False Null ~"),
    lineKey: /[ \t]*(?:-[ \t]+)?([^\s#:"'][^#:\n]*?|"[^"\n]*"|'[^'\n]*')(?=[ \t]*:(?:[ \t]|\n|$))/y,
    extras: [[/[&*][A-Za-z0-9_-]+/y, "variable"]]
  });

  define("toml ini cfg conf properties editorconfig gitconfig env dotenv", {
    lineComments: ["#", ";"],
    commentNeedsSpace: true,
    strings: ["\"\"\"", "'''", "\"", "'"],
    literals: words("true false"),
    lineSection: /[ \t]*\[\[?[^\]\n]*\]\]?/y,
    lineKey: /[ \t]*([A-Za-z0-9_.\-"']+)(?=[ \t]*[=:])/y
  });

  define("tex latex", {
    lineComments: ["%"],
    extras: [[/\\[A-Za-z@]+\*?/y, "keyword"], [/\\./y, "keyword"]]
  });

  define("dockerfile docker containerfile", {
    lineComments: ["#"],
    commentNeedsSpace: true,
    strings: ["\"", "'"],
    caseInsensitive: true,
    keywords: words("from as run cmd label maintainer expose env add copy entrypoint volume user workdir arg "
      + "onbuild stopsignal healthcheck shell"),
    extras: SHELL.extras
  });

  define("makefile make mk mak", {
    lineComments: ["#"],
    strings: ["\"", "'"],
    lineKey: /([A-Za-z0-9_.\-\/$()%]+)(?=[ \t]*::?(?!=))/y,
    lineKeyClass: "function",
    extras: [[/\$(?:\([^)\n]*\)|\{[^}\n]*\}|[@<^+*?%])/y, "variable"]]
  });

  define("lua", {
    lineComments: ["--"],
    blockComment: ["--[[", "]]"],
    strings: ["\"", "'"],
    keywords: words("and break do else elseif end for function goto if in local not or repeat return then "
      + "until while"),
    literals: words("true false nil self"),
    builtins: words("print pairs ipairs require table string math tostring tonumber type assert error pcall")
  });

  define("r", {
    lineComments: ["#"],
    strings: ["\"", "'"],
    keywords: words("if else repeat while function for in next break return library require"),
    literals: words("TRUE FALSE NULL NA NaN Inf T F")
  });

  define("css scss sass less", { mode: "css" });
  define("html htm xhtml xml svg plist xaml xsl xslt rss atom vue", { mode: "markup" });
  define("diff patch", { mode: "diff" });

  // ---------------------------------------------------------------------------
  // Generic tokenizer

  function commentAllowed(code, index, spec) {
    return !spec.commentNeedsSpace || index === 0 || /\s/.test(code[index - 1]);
  }

  function readString(code, index, spec) {
    let start = index;
    if (spec.stringPrefix && !isWordCharacter(code[index - 1])) {
      spec.stringPrefix.lastIndex = index;
      const prefix = spec.stringPrefix.exec(code);
      if (prefix) {
        start = index + prefix[0].length;
      }
    }

    if (spec.strings) {
      for (const quote of spec.strings) {
        if (!code.startsWith(quote, start)) {
          continue;
        }
        const multiline = quote.length === 3 || quote === "`";
        let position = start + quote.length;
        while (position < code.length) {
          const character = code[position];
          if (character === "\\") {
            position += 2;
            continue;
          }
          if (code.startsWith(quote, position)) {
            return position + quote.length;
          }
          if (character === "\n" && !multiline) {
            return position;
          }
          position += 1;
        }
        return code.length;
      }
    }

    if (spec.charLiteral) {
      spec.charLiteral.lastIndex = index;
      const match = spec.charLiteral.exec(code);
      if (match) {
        return index + match[0].length;
      }
    }
    return index;
  }

  function highlightGeneric(code, spec) {
    const length = code.length;
    let output = "";
    let plainStart = 0;
    let index = 0;
    let atLineStart = true;

    const flush = (end) => {
      if (end > plainStart) {
        output += escapeHTML(code.slice(plainStart, end));
      }
    };
    const emit = (className, start, end) => {
      flush(start);
      output += span(className, code.slice(start, end));
      plainStart = end;
    };

    while (index < length) {
      const character = code[index];

      if (atLineStart) {
        atLineStart = false;
        if (spec.lineSection) {
          spec.lineSection.lastIndex = index;
          const match = spec.lineSection.exec(code);
          if (match && match[0].trim()) {
            emit("type", index, index + match[0].length);
            index += match[0].length;
            continue;
          }
        }
        if (spec.lineKey) {
          spec.lineKey.lastIndex = index;
          const match = spec.lineKey.exec(code);
          if (match && match[1] && match[1].trim()) {
            const end = index + match[0].length;
            emit(spec.lineKeyClass || "attr", end - match[1].length, end);
            index = end;
            continue;
          }
        }
      }

      if (character === "\n") {
        atLineStart = true;
        index += 1;
        continue;
      }

      if (spec.blockComment && code.startsWith(spec.blockComment[0], index)) {
        const close = code.indexOf(spec.blockComment[1], index + spec.blockComment[0].length);
        const end = close === -1 ? length : close + spec.blockComment[1].length;
        emit("comment", index, end);
        index = end;
        continue;
      }

      if (spec.lineComments
        && spec.lineComments.some((marker) => code.startsWith(marker, index))
        && commentAllowed(code, index, spec)) {
        const close = code.indexOf("\n", index);
        const end = close === -1 ? length : close;
        emit("comment", index, end);
        index = end;
        continue;
      }

      const stringEnd = readString(code, index, spec);
      if (stringEnd > index) {
        let className = "string";
        if (spec.jsonKeys) {
          let next = stringEnd;
          while (next < length && (code[next] === " " || code[next] === "\t")) {
            next += 1;
          }
          if (code[next] === ":") {
            className = "attr";
          }
        }
        emit(className, index, stringEnd);
        index = stringEnd;
        continue;
      }

      if (spec.extras) {
        let matched = 0;
        for (const [pattern, className] of spec.extras) {
          pattern.lastIndex = index;
          const match = pattern.exec(code);
          if (match && match[0].length) {
            emit(className, index, index + match[0].length);
            matched = match[0].length;
            break;
          }
        }
        if (matched) {
          index += matched;
          continue;
        }
      }

      if ((/[0-9]/.test(character) || (character === "." && /[0-9]/.test(code[index + 1] || "")))
        && !isWordCharacter(code[index - 1])) {
        NUMBER.lastIndex = index;
        const match = NUMBER.exec(code);
        if (match) {
          emit("number", index, index + match[0].length);
          index += match[0].length;
          continue;
        }
      }

      if (/[A-Za-z_$]/.test(character)) {
        IDENTIFIER.lastIndex = index;
        const word = IDENTIFIER.exec(code)[0];
        const end = index + word.length;
        const lookup = spec.caseInsensitive ? word.toLowerCase() : word;
        let className = null;
        if (spec.keywords && spec.keywords.has(lookup)) {
          className = "keyword";
        } else if (spec.literals && spec.literals.has(lookup)) {
          className = "literal";
        } else if (spec.builtins && spec.builtins.has(lookup)) {
          className = "builtin";
        } else if (spec.capitalizedTypes && CAPITALIZED_TYPE.test(word)) {
          className = "type";
        } else if (code[end] === "(") {
          className = "function";
        }
        if (className) {
          emit(className, index, end);
        }
        index = end;
        continue;
      }

      index += 1;
    }

    flush(length);
    return output;
  }

  // ---------------------------------------------------------------------------
  // CSS, markup and diff

  const CSS_TOKEN = new RegExp([
    "(\\/\\*[\\s\\S]*?(?:\\*\\/|$))",                 // 1 comment
    "(\"(?:\\\\.|[^\"\\\\\\n])*\"?|'(?:\\\\.|[^'\\\\\\n])*'?)", // 2 string
    "(@[\\w-]+)",                                      // 3 at-rule
    "(#[\\da-fA-F]{3,8}\\b)",                          // 4 hex color
    "(-?(?:\\d+\\.?\\d*|\\.\\d+)(?:[a-zA-Z%]+)?)",     // 5 number
    "([{}])",                                          // 6 brace
    "(--?[A-Za-z_][\\w-]*|[A-Za-z_][\\w-]*)(?=\\s*:(?!:))", // 7 property (inside braces)
    "([.#][\\w-]+)",                                   // 8 class / id
    "(![A-Za-z]+)",                                    // 9 !important
    "([A-Za-z_][\\w-]*)"                               // 10 identifier
  ].join("|"), "g");

  function highlightCSS(code) {
    let output = "";
    let last = 0;
    let depth = 0;
    CSS_TOKEN.lastIndex = 0;
    for (let match = CSS_TOKEN.exec(code); match; match = CSS_TOKEN.exec(code)) {
      if (!match[0]) {
        CSS_TOKEN.lastIndex += 1;
        continue;
      }
      output += escapeHTML(code.slice(last, match.index));
      last = match.index + match[0].length;

      let className = null;
      if (match[1]) {
        className = "comment";
      } else if (match[2]) {
        className = "string";
      } else if (match[3] || match[9]) {
        className = "keyword";
      } else if (match[4]) {
        className = depth > 0 ? "number" : "type";
      } else if (match[5]) {
        className = depth > 0 ? "number" : null;
      } else if (match[6]) {
        depth = match[6] === "{" ? depth + 1 : Math.max(0, depth - 1);
      } else if (match[7]) {
        className = depth > 0 ? "attr" : "tag";
      } else if (match[8]) {
        className = depth > 0 ? null : "type";
      } else if (match[10]) {
        className = depth > 0 ? null : "tag";
      }
      output += className ? span(className, match[0]) : escapeHTML(match[0]);
    }
    return output + escapeHTML(code.slice(last));
  }

  // Tags are matched up to the next `<` or `>` so unterminated quotes can't
  // cause catastrophic backtracking; attributes are tokenized separately.
  const MARKUP_TOKEN = /<!--[\s\S]*?(?:-->|$)|<!\[CDATA\[[\s\S]*?(?:\]\]>|$)|<\?[^<>]*>?|<![^<>]*>?|<\/?[A-Za-z][^<>]*>?|&#?[A-Za-z0-9]+;/g;
  const MARKUP_ATTRIBUTE = /(\s+)([^\s=/>]+)(?:(\s*=\s*)("[^"]*"|'[^']*'|[^\s>]+))?/g;

  function highlightTag(tag) {
    const match = /^(<\/?)([^\s/>]+)([\s\S]*?)(\/?>)?$/.exec(tag);
    if (!match) {
      return escapeHTML(tag);
    }
    let output = escapeHTML(match[1]) + span("tag", match[2]);
    let last = 0;
    const attributes = match[3];
    MARKUP_ATTRIBUTE.lastIndex = 0;
    for (let attribute = MARKUP_ATTRIBUTE.exec(attributes); attribute; attribute = MARKUP_ATTRIBUTE.exec(attributes)) {
      output += escapeHTML(attributes.slice(last, attribute.index));
      output += escapeHTML(attribute[1]) + span("attr", attribute[2]);
      if (attribute[3]) {
        output += escapeHTML(attribute[3]) + span("string", attribute[4]);
      }
      last = attribute.index + attribute[0].length;
    }
    return output + escapeHTML(attributes.slice(last)) + escapeHTML(match[4] || "");
  }

  function highlightMarkup(code) {
    let output = "";
    let last = 0;
    MARKUP_TOKEN.lastIndex = 0;
    for (let match = MARKUP_TOKEN.exec(code); match; match = MARKUP_TOKEN.exec(code)) {
      output += escapeHTML(code.slice(last, match.index));
      const token = match[0];
      if (token.startsWith("<!--")) {
        output += span("comment", token);
      } else if (token.startsWith("<![CDATA[")) {
        output += span("string", token);
      } else if (token.startsWith("<?") || token.startsWith("<!")) {
        output += span("meta", token);
      } else if (token.startsWith("&")) {
        output += span("literal", token);
      } else {
        output += highlightTag(token);
      }
      last = match.index + token.length;
    }
    return output + escapeHTML(code.slice(last));
  }

  function highlightDiff(code) {
    return code.split("\n").map((line) => {
      let className = null;
      if (/^(?:\+\+\+|---)(?:\s|$)/.test(line) || /^(?:diff|index) /.test(line) || line.startsWith("@@")) {
        className = "meta";
      } else if (line.startsWith("+")) {
        className = "addition";
      } else if (line.startsWith("-")) {
        className = "deletion";
      }
      return className ? span(className, line) : escapeHTML(line);
    }).join("\n");
  }

  window.CodeEditHighlighter = {
    highlight(code, language) {
      const spec = languages.get(String(language || "").toLowerCase());
      if (!spec) {
        return null;
      }
      switch (spec.mode) {
      case "css":
        return highlightCSS(code);
      case "markup":
        return highlightMarkup(code);
      case "diff":
        return highlightDiff(code);
      default:
        return highlightGeneric(code, spec);
      }
    },

    supports(language) {
      return languages.has(String(language || "").toLowerCase());
    }
  };
})();
