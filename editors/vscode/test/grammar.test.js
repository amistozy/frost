'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

const grammarPath = path.join(__dirname, '..', 'frost.tmLanguage.json');
const grammar = JSON.parse(fs.readFileSync(grammarPath, 'utf8'));

function translatePattern(pattern) {
  return pattern
    .replace(/\[\[:blank:\]\]/g, '[ \\t]')
    .replace(/\[\[:alpha:\]\]/g, '[A-Za-z]')
    .replace(/\[\[:digit:\]\]/g, '[0-9]');
}

function compilePattern(pattern) {
  return new RegExp(translatePattern(pattern));
}

function checkPatternList(patterns) {
  for (const entry of patterns) {
    if (typeof entry.include === 'string') {
      assert.ok(
        entry.include.startsWith('#'),
        'include must reference the repository: ' + entry.include
      );
      const key = entry.include.slice(1);
      assert.ok(
        Object.prototype.hasOwnProperty.call(grammar.repository, key),
        'missing repository entry: ' + entry.include
      );
      continue;
    }
    if (typeof entry.match === 'string') {
      compilePattern(entry.match);
    }
    if (typeof entry.begin === 'string') {
      compilePattern(entry.begin);
    }
    if (typeof entry.end === 'string') {
      compilePattern(entry.end);
    }
    if (Array.isArray(entry.patterns)) {
      checkPatternList(entry.patterns);
    }
  }
}

function collectRules(patterns, inheritedName, out) {
  for (const entry of patterns) {
    if (typeof entry.include === 'string') {
      const key = entry.include.slice(1);
      const rule = grammar.repository[key];
      if (rule === undefined) {
        continue;
      }
      if (Array.isArray(rule.patterns)) {
        collectRules(rule.patterns, rule.name || inheritedName, out);
      } else if (typeof rule.match === 'string') {
        out.push({
          name: rule.name || inheritedName,
          source: key,
          regex: new RegExp(translatePattern(rule.match), 'g'),
        });
      }
      continue;
    }
    if (Array.isArray(entry.patterns)) {
      collectRules(entry.patterns, entry.name || inheritedName, out);
    } else if (typeof entry.match === 'string') {
      out.push({
        name: entry.name || inheritedName,
        source: 'inline',
        regex: new RegExp(translatePattern(entry.match), 'g'),
      });
    }
  }
}

const rules = [];
collectRules(grammar.patterns, undefined, rules);

function tokenize(line) {
  const tokens = [];
  let position = 0;
  while (position < line.length) {
    let best;
    for (const rule of rules) {
      rule.regex.lastIndex = position;
      const match = rule.regex.exec(line);
      if (!match || match[0].length === 0) {
        continue;
      }
      if (best === undefined || match.index < best.index) {
        best = {
          index: match.index,
          text: match[0],
          name: rule.name,
          source: rule.source,
        };
      }
    }
    if (best === undefined) {
      position += 1;
      continue;
    }
    tokens.push({
      text: best.text,
      name: best.name,
      source: best.source,
      index: best.index,
    });
    position = best.index + best.text.length;
  }
  return tokens;
}

function named(line) {
  return tokenize(line).map(token => [token.text, token.name]);
}

test('grammar JSON is well-formed and every regex and include resolves', () => {
  assert.equal(grammar.scopeName, 'source.frost');
  assert.ok(Array.isArray(grammar.patterns));
  assert.ok(grammar.repository && typeof grammar.repository === 'object');
  checkPatternList(grammar.patterns);
  for (const rule of Object.values(grammar.repository)) {
    checkPatternList([rule]);
  }
});

test('grammar highlights UCS keywords and reserved words', () => {
  assert.deepStrictEqual(named('if! $x is 1 then $x else 0'), [
    ['if!', 'keyword.control.conditional.frost'],
    ['$x', 'variable.other.frost'],
    ['is', 'keyword.control.frost'],
    ['1', 'constant.numeric.frost'],
    ['then', 'keyword.control.frost'],
    ['$x', 'variable.other.frost'],
    ['else', 'keyword.control.frost'],
    ['0', 'constant.numeric.frost'],
  ]);

  assert.deepStrictEqual(named('if? true and false'), [
    ['if?', 'keyword.control.conditional.frost'],
    ['true', 'constant.language.frost'],
    ['and', 'keyword.control.frost'],
    ['false', 'constant.language.frost'],
  ]);

  assert.deepStrictEqual(named('if !x then 1 else 2'), [
    ['if', 'keyword.control.frost'],
    ['!', 'keyword.operator.frost'],
    ['x', 'entity.name.function.frost'],
    ['then', 'keyword.control.frost'],
    ['1', 'constant.numeric.frost'],
    ['else', 'keyword.control.frost'],
    ['2', 'constant.numeric.frost'],
  ]);

  assert.deepStrictEqual(named('true false nil self'), [
    ['true', 'constant.language.frost'],
    ['false', 'constant.language.frost'],
    ['nil', 'constant.language.frost'],
    ['self', 'variable.language.frost'],
  ]);
});

test('grammar keeps reserved words out of $ and & names', () => {
  assert.deepStrictEqual(named('$with &is is with as'), [
    ['$with', 'variable.other.frost'],
    ['&is', 'entity.name.function.frost'],
    ['is', 'keyword.control.frost'],
    ['with', 'keyword.control.frost'],
    ['as', 'keyword.control.frost'],
  ]);
});

test('grammar highlights single and double pipe as operators', () => {
  assert.deepStrictEqual(named('$x = 1 | 2'), [
    ['$x', 'variable.other.frost'],
    ['=', 'keyword.operator.frost'],
    ['1', 'constant.numeric.frost'],
    ['|', 'keyword.operator.frost'],
    ['2', 'constant.numeric.frost'],
  ]);

  assert.deepStrictEqual(named('$x || $y'), [
    ['$x', 'variable.other.frost'],
    ['||', 'keyword.operator.frost'],
    ['$y', 'variable.other.frost'],
  ]);
});

test('grammar keeps comments and labelled literals intact', () => {
  assert.deepStrictEqual(named('// is with | $x'), [
    ['// is with | $x', 'comment.line.double-slash.frost'],
  ]);

  assert.deepStrictEqual(named('?{1}'), [
    ['?{', 'punctuation.section.labelled.begin.frost'],
    ['1', 'constant.numeric.frost'],
    ['}', 'punctuation.section.frost'],
  ]);
});
