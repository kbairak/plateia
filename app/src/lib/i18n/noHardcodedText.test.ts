import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import ts from 'typescript';
import { describe, expect, it } from 'vitest';

const SRC = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
// Internal moderation UI lives in src/moderation and is intentionally English-only, outside catalogs.
const ROOTS = ['app', 'components', 'pages'].map((dir) => path.join(SRC, dir));
const SETTERS = new Set([
  'setError',
  'setToast',
  'setNotificationError',
  'setDeleteError',
  'setLocaleError',
  'onDone',
]);
const USER_ATTRS = new Set(['aria-label', 'placeholder', 'title', 'alt']);
const USER_PROPS = new Set(['label', 'title', 'hint', 'placeholder']);
const ALLOWED = new Set(['Plateia']);

function walk(dir: string): string[] {
  if (!fs.existsSync(dir)) return [];
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) return walk(full);
    if (!/\.tsx$/.test(entry.name) || /\.test\.tsx$/.test(entry.name)) return [];
    return [full];
  });
}

function hasCopy(value: string): boolean {
  const trimmed = value.trim();
  if (!trimmed || ALLOWED.has(trimmed)) return false;
  return /\p{L}/u.test(trimmed);
}

function scan(file: string): string[] {
  const text = fs.readFileSync(file, 'utf8');
  const source = ts.createSourceFile(file, text, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
  const violations: string[] = [];
  const report = (node: ts.Node, value: string) => {
    const { line } = source.getLineAndCharacterOfPosition(node.getStart(source));
    violations.push(`${path.relative(SRC, file)}:${line + 1}: ${JSON.stringify(value)}`);
  };
  const visit = (node: ts.Node) => {
    if (ts.isJsxText(node) && hasCopy(node.text)) report(node, node.text);
    if (ts.isJsxAttribute(node) && USER_ATTRS.has(node.name.getText(source))) {
      const init = node.initializer;
      if (init && ts.isStringLiteral(init) && hasCopy(init.text)) report(init, init.text);
      if (
        init &&
        ts.isJsxExpression(init) &&
        init.expression &&
        ts.isStringLiteralLike(init.expression) &&
        hasCopy(init.expression.text)
      ) {
        report(init.expression, init.expression.text);
      }
    }
    if (
      ts.isCallExpression(node) &&
      ts.isIdentifier(node.expression) &&
      SETTERS.has(node.expression.text)
    ) {
      for (const arg of node.arguments) {
        if (ts.isStringLiteralLike(arg) && hasCopy(arg.text)) report(arg, arg.text);
      }
    }
    if (
      ts.isPropertyAssignment(node) &&
      ts.isIdentifier(node.name) &&
      USER_PROPS.has(node.name.text) &&
      ts.isStringLiteralLike(node.initializer) &&
      hasCopy(node.initializer.text)
    ) {
      report(node.initializer, node.initializer.text);
    }
    ts.forEachChild(node, visit);
  };
  visit(source);
  return violations;
}

describe('no hardcoded user-facing copy', () => {
  it('routes all JSX text, user-facing attributes, and UI state copy through catalogs', () => {
    const violations = ROOTS.flatMap(walk).flatMap(scan);
    expect(violations).toEqual([]);
  });
});
