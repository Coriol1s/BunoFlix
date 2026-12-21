#!/usr/bin/env node
// Generates Navigator's Lucide icon data for the native Apple app.
//
// It takes each icon's SVG elements from lucide-react-native at the version
// in LUCIDE_VERSION, and writes them as Swift to NavigatorKit. The SwiftUI view `LucideIcon` strokes
// them at any size and stroke width. It also copies Lucide's ISC license
// next to the other bundled licenses.
//
// Usage, from the repository root:
//
//   node apple/scripts/generate-lucide-icons.mjs [path/to/lucide-react-native]
//
// Pass the package path, or set LUCIDE_DIR. To get the package:
//
//   npm pack lucide-react-native@1.82.0 && tar -xzf lucide-react-native-1.82.0.tgz
//   node apple/scripts/generate-lucide-icons.mjs package
//
// To add an icon, add its Lucide component name to EXTRA_ICONS and run again.

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const LUCIDE_VERSION = '1.82.0';

// The icons the Expo app imported. It was archived at the archive/expo-app
// tag, so the list is kept here.
const EXPO_ICONS = [
  'ArrowRight', 'Captions', 'CaptionsOff', 'Check', 'ChevronLeft', 'ChevronRight', 'ChevronsLeft',
  'ChevronsRight', 'ChevronsUpDown', 'CircleHelp', 'CircleMinus', 'Clapperboard', 'Crop', 'ExternalLink',
  'FastForward', 'Film', 'Gauge', 'Globe2', 'Heart', 'House', 'Info', 'ListVideo', 'Lock', 'Moon',
  'MoveHorizontal', 'Pause', 'Play', 'RefreshCw', 'RotateCcw', 'Scan', 'Search', 'SearchX', 'Server',
  'ServerOff', 'Settings', 'Shuffle', 'SlidersHorizontal', 'Star', 'Sun', 'Tv', 'User', 'X', 'Zap',
];

const EXTRA_ICONS = [
  // Genre chips on the title page (NavigatorKit `GenreIcon`).
  'BookUser', 'Camera', 'Cctv', 'Compass', 'Dices', 'Drama', 'FingerprintPattern', 'Flame', 'Ghost',
  'HeartCrack', 'Landmark', 'Laugh', 'MicVocal', 'Music', 'Newspaper', 'Palette', 'Rocket', 'Rose',
  'ScrollText', 'Sparkles', 'Swords', 'ToyBrick', 'Trophy', 'UsersRound', 'VenetianMask', 'WandSparkles',
  // The download ring's ready state.
  'ArrowDown',
  // Title page actions.
  'ChevronDown', 'Download', 'Eye', 'EyeOff',
  // Ask Navigator's Send button.
  'ArrowUp',
  // The Request pill's states on the title page.
  'CircleSlash', 'Clock', 'Plus',
];

// Icons from Lucide Lab (github.com/lucide-icons/lucide-lab), Lucide's own
// set for icons drawn to its design guide but not yet in the main package.
// Same ISC license and copyright as Lucide. Copied from icons/<name>.svg.
const LAB_ICONS = {
  Cactus: {
    node: [
      ['path', { d: 'M5 8v6a2 2 0 0 0 2 2h2' }],
      ['path', { d: 'M15 14h2a2 2 0 0 0 2-2V6' }],
      ['path', { d: 'M9 22V5a3 3 0 1 1 6 0v17' }],
      ['path', { d: 'M7 22h10' }],
    ],
  },
};

// Navigator's own glyphs on the Lucide grid, from the Expo app's
// mobile/components/playback/player-icons.tsx (Back 10 and Forward 10).
const CUSTOM_ICONS = {
  Seek10Backward: {
    source: 'mobile/components/playback/player-icons.tsx',
    strokeWidth: 1.75,
    node: [
      ['path', { d: 'M10 4.5h2a8.5 8.5 0 1 1-7.36 4.25' }],
      ['path', { d: 'M12.5 2 10 4.5 12.5 7' }],
      ['path', { d: 'M7.75 11 9.25 9.5v7' }],
      ['rect', { x: 12.25, y: 9.5, width: 4.25, height: 7, rx: 2.125 }],
    ],
  },
  Seek10Forward: {
    source: 'mobile/components/playback/player-icons.tsx',
    strokeWidth: 1.75,
    node: [
      ['path', { d: 'M14 4.5h-2a8.5 8.5 0 1 0 7.36 4.25' }],
      ['path', { d: 'M11.5 2 14 4.5 11.5 7' }],
      ['path', { d: 'M7.75 11 9.25 9.5v7' }],
      ['rect', { x: 12.25, y: 9.5, width: 4.25, height: 7, rx: 2.125 }],
    ],
  },
};

const here = path.dirname(fileURLToPath(import.meta.url));
const repo = path.resolve(here, '../..');
const lucideArg = process.argv[2] ?? process.env.LUCIDE_DIR;
const output = path.join(repo, 'apple/Packages/NavigatorKit/Sources/NavigatorKit/LucideIcons.swift');
const licenseOutput = path.join(repo, 'apple/Navigator/DesignSystem/Licenses/Lucide-LICENSE.txt');

function fail(message) {
  console.error(message);
  process.exit(1);
}

if (!lucideArg) fail(`Pass the path to lucide-react-native ${LUCIDE_VERSION}, or set LUCIDE_DIR.`);
const lucideDir = path.resolve(lucideArg);
const installed = JSON.parse(fs.readFileSync(path.join(lucideDir, 'package.json'), 'utf8')).version;
if (installed !== LUCIDE_VERSION) fail(`${lucideDir} is lucide-react-native ${installed}; Navigator pins ${LUCIDE_VERSION}.`);

const names = new Set([...EXPO_ICONS, ...EXTRA_ICONS]);

const iconsDir = path.join(lucideDir, 'dist/esm/icons');

function kebab(name) {
  return name
    .replace(/Icon$/, '')
    .replace(/([a-z0-9])([A-Z])/g, '$1-$2')
    .replace(/([A-Za-z])([0-9])/g, '$1-$2')
    .toLowerCase();
}

/** Reads an icon module, following alias re-exports such as circle-help. */
function iconData(file, seen = new Set()) {
  if (seen.has(file)) fail(`Alias loop at ${file}`);
  seen.add(file);
  const text = fs.readFileSync(file, 'utf8');
  const alias = text.match(/export\s*\{\s*default\s*\}\s*from\s*['"]\.\/([^'"]+)['"]/);
  if (alias) return iconData(path.join(path.dirname(file), alias[1]), seen);
  const literal = text.match(/const __iconData = (\{[\s\S]*?\n\});/);
  if (!literal) fail(`No icon data in ${file}`);
  // The package is a local, pinned dependency; its literal is plain data.
  return new Function(`return ${literal[1]};`)();
}

const SWIFT_KEYWORDS = new Set(['repeat', 'return', 'switch', 'case', 'default', 'import', 'in', 'is', 'as', 'do', 'if', 'else', 'for', 'while', 'let', 'var', 'func', 'class', 'struct', 'enum', 'protocol', 'extension', 'self', 'super', 'true', 'false', 'nil', 'where', 'try', 'throw', 'defer', 'guard', 'operator', 'static', 'subscript', 'init', 'deinit', 'internal', 'private', 'public', 'fileprivate', 'open', 'inout', 'any', 'some', 'Type']);

function caseName(name) {
  const base = name.replace(/Icon$/, '');
  const result = base[0].toLowerCase() + base.slice(1);
  return SWIFT_KEYWORDS.has(result) ? `\`${result}\`` : result;
}

function number(value, attribute) {
  const parsed = Number(value);
  if (!Number.isFinite(parsed)) fail(`Bad number ${value} for ${attribute}`);
  return Number.isInteger(parsed) ? `${parsed}` : `${parsed}`;
}

function swiftString(value) {
  return JSON.stringify(value);
}

function points(list) {
  return list.trim().split(/[\s,]+/).map(value => number(value, 'points')).join(', ');
}

function element([tag, attributes]) {
  const a = attributes;
  switch (tag) {
    case 'path': return `.path(${swiftString(a.d)})`;
    case 'circle': return `.circle(cx: ${number(a.cx, 'cx')}, cy: ${number(a.cy, 'cy')}, r: ${number(a.r, 'r')})`;
    case 'ellipse': return `.ellipse(cx: ${number(a.cx, 'cx')}, cy: ${number(a.cy, 'cy')}, rx: ${number(a.rx, 'rx')}, ry: ${number(a.ry, 'ry')})`;
    case 'rect': {
      const rx = a.rx ?? a.ry ?? 0;
      const ry = a.ry ?? a.rx ?? 0;
      return `.rect(x: ${number(a.x ?? 0, 'x')}, y: ${number(a.y ?? 0, 'y')}, width: ${number(a.width, 'width')}, height: ${number(a.height, 'height')}, rx: ${number(rx, 'rx')}, ry: ${number(ry, 'ry')})`;
    }
    case 'line': return `.line(x1: ${number(a.x1, 'x1')}, y1: ${number(a.y1, 'y1')}, x2: ${number(a.x2, 'x2')}, y2: ${number(a.y2, 'y2')})`;
    case 'polyline': return `.polyline([${points(a.points)}])`;
    case 'polygon': return `.polygon([${points(a.points)}])`;
    default: fail(`Unsupported SVG element <${tag}>`);
  }
}

const icons = [];
for (const name of [...names].sort()) {
  const file = path.join(iconsDir, `${kebab(name)}.mjs`);
  if (!fs.existsSync(file)) fail(`No Lucide icon file for ${name} (${file})`);
  const data = iconData(file);
  icons.push({ name, swift: caseName(name), raw: kebab(name), lucide: data.name, node: data.node, strokeWidth: 2 });
}
for (const [name, lab] of Object.entries(LAB_ICONS)) {
  icons.push({ name, swift: caseName(name), raw: `lab-${kebab(name)}`, lucide: null, lab: kebab(name), node: lab.node, strokeWidth: 2 });
}
for (const [name, custom] of Object.entries(CUSTOM_ICONS)) {
  icons.push({ name, swift: caseName(name), raw: `navigator-${kebab(name)}`, lucide: null, source: custom.source, node: custom.node, strokeWidth: custom.strokeWidth });
}

const lines = [];
lines.push('// Generated by apple/scripts/generate-lucide-icons.mjs. Do not edit by hand.');
lines.push(`// Icon geometry from lucide-react-native ${installed} (ISC License).`);
lines.push('');
lines.push('import Foundation');
lines.push('');
lines.push('/// Every Lucide icon the Expo app imports, the extra icons the Apple app');
lines.push('/// uses, Lucide Lab icons, and Navigator glyphs drawn on the Lucide grid.');
lines.push('/// Draw them with the app\'s `LucideIcon` view.');
lines.push('public enum Lucide: String, CaseIterable, Sendable {');
for (const icon of icons) {
  const doc = icon.lucide
    ? `Lucide \`${icon.lucide}\` (\`${icon.name}\` in ${EXTRA_ICONS.includes(icon.name) ? 'the Apple app only' : 'mobile'}).`
    : icon.lab ? `Lucide Lab \`${icon.lab}\`.` : `Navigator glyph from \`${icon.source}\`.`;
  lines.push(`    /// ${doc}`);
  lines.push(`    case ${icon.swift} = ${swiftString(icon.raw)}`);
}
lines.push('');
lines.push(`    /// The lucide-react-native version the geometry comes from.`);
lines.push(`    public static let packageVersion = ${swiftString(installed)}`);
lines.push('');
lines.push('    /// The SVG elements on the 24 x 24 grid.');
lines.push('    public var elements: [IconElement] {');
lines.push('        switch self {');
for (const icon of icons) {
  lines.push(`        case .${icon.swift.replace(/`/g, '')}:`);
  lines.push('            [');
  for (const node of icon.node) lines.push(`                ${element(node)},`);
  lines.push('            ]');
}
lines.push('        }');
lines.push('    }');
lines.push('');
lines.push('    /// The stroke width mobile draws the icon with by default.');
lines.push('    public var defaultStrokeWidth: Double {');
const widths = new Map();
for (const icon of icons.filter(icon => icon.strokeWidth !== 2)) {
  widths.set(icon.strokeWidth, [...(widths.get(icon.strokeWidth) ?? []), '.' + icon.swift.replace(/`/g, '')]);
}
if (widths.size) {
  lines.push('        switch self {');
  for (const [width, cases] of widths) lines.push(`        case ${cases.join(', ')}: ${width}`);
  lines.push('        default: 2');
  lines.push('        }');
} else {
  lines.push('        2');
}
lines.push('    }');
lines.push('}');
lines.push('');

fs.writeFileSync(output, lines.join('\n'));
fs.mkdirSync(path.dirname(licenseOutput), { recursive: true });
fs.copyFileSync(path.join(lucideDir, 'LICENSE'), licenseOutput);
console.log(`Wrote ${icons.length} icons (lucide-react-native ${installed}) to ${path.relative(repo, output)}`);
