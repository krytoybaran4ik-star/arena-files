// Собирает готовое место Roblox: roblox/Blockdoms.rbxlx.
// Все скрипты из roblox/src попадают в нужные службы. Файл открывается в Roblox Studio: File → Open.
// Запуск из папки roblox/:  node tools/build_place.mjs
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '..');
const src = path.join(root, 'src');
const outFile = path.join(root, 'Blockdoms.rbxlx');
const webCopy = path.resolve(root, '..', 'public', 'Blockdoms.rbxlx');

let counter = 0;
const ref = () => 'RBX' + (counter++).toString(16).toUpperCase().padStart(32, '0');
const escXml = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
// В CDATA нельзя встречать ]]>; разбиваем последовательность
const cdata = (s) => '<![CDATA[' + s.split(']]>').join(']]]]><![CDATA[>') + ']]>';

const baseName = (file) => file.replace(/\.server\.luau$|\.client\.luau$|\.luau$/, '');
const scriptClass = (file) => (file.endsWith('.server.luau') ? 'Script' : file.endsWith('.client.luau') ? 'LocalScript' : 'ModuleScript');

function item(indent, cls, name, children = [], source = null, extraProps = []) {
	const pad = '  '.repeat(indent);
	const lines = [];
	lines.push(`${pad}<Item class="${cls}" referent="${ref()}">`);
	lines.push(`${pad}  <Properties>`);
	lines.push(`${pad}    <string name="Name">${escXml(name)}</string>`);
	if (cls === 'Script' || cls === 'LocalScript') {
		lines.push(`${pad}    <bool name="Disabled">false</bool>`);
	}
	for (const p of extraProps) {
		lines.push(`${pad}    ${p}`);
	}
	if (source !== null) {
		lines.push(`${pad}    <ProtectedString name="Source">${cdata(source)}</ProtectedString>`);
	}
	lines.push(`${pad}  </Properties>`);
	for (const child of children) {
		lines.push(child);
	}
	lines.push(`${pad}</Item>`);
	return lines.join('\n');
}

// Содержимое папки: подпапки становятся Folder, файлы .luau — скриптами
function renderDir(dir, indent) {
	const entries = fs.readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name));
	const out = [];
	for (const e of entries) {
		const full = path.join(dir, e.name);
		if (e.isDirectory()) {
			out.push(item(indent, 'Folder', e.name, renderDir(full, indent + 1)));
		} else if (e.name.endsWith('.luau')) {
			const source = fs.readFileSync(full, 'utf8');
			out.push(item(indent, scriptClass(e.name), baseName(e.name), [], source));
		}
	}
	return out;
}

function service(indent, cls, name, children) {
	return item(indent, cls, name, children);
}

const shared = renderDir(path.join(src, 'Shared'), 3);
const server = renderDir(path.join(src, 'Server'), 3);
const client = renderDir(path.join(src, 'Client'), 4);

const lobbySpawn = item(1, 'SpawnLocation', 'Lobby', [], null, [
	'<bool name="Anchored">true</bool>',
	'<bool name="CanCollide">true</bool>',
	'<bool name="Enabled">true</bool>',
	'<bool name="Neutral">true</bool>',
	'<int name="Duration">0</int>',
	'<float name="Transparency">1</float>',
	'<Vector3 name="size"><X>40</X><Y>2</Y><Z>40</Z></Vector3>',
	'<CoordinateFrame name="CFrame"><X>0</X><Y>260</Y><Z>0</Z><R00>1</R00><R01>0</R01><R02>0</R02><R10>0</R10><R11>1</R11><R12>0</R12><R20>0</R20><R21>0</R21><R22>1</R22></CoordinateFrame>',
]);
const terrainItem = item(1, 'Terrain', 'Terrain');
const workspaceItem = item(0, 'Workspace', 'Workspace', [terrainItem, lobbySpawn], null, [
	'<bool name="StreamingEnabled">false</bool>',
]);

const parts = [];
parts.push('<roblox xmlns:xmime="http://www.w3.org/2005/05/xmlmime" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:noNamespaceSchemaLocation="http://www.roblox.com/roblox.xsd" version="4">');
parts.push('<Meta name="ExplicitAutoJoints">true</Meta>');
parts.push(workspaceItem);
parts.push(service(0, 'ReplicatedStorage', 'ReplicatedStorage', [item(1, 'Folder', 'Shared', shared)]));
parts.push(service(0, 'ServerScriptService', 'ServerScriptService', [item(1, 'Folder', 'Server', server)]));
parts.push(service(0, 'StarterPlayer', 'StarterPlayer', [item(1, 'StarterPlayerScripts', 'StarterPlayerScripts', [item(2, 'Folder', 'Client', client)])]));
parts.push('</roblox>');

const xml = parts.join('\n') + '\n';
fs.writeFileSync(outFile, xml, 'utf8');
const scripts = (xml.match(/class="(Script|LocalScript|ModuleScript)"/g) || []).length;
console.log(`Готово: ${path.relative(process.cwd(), outFile)} — скриптов: ${scripts}`);

if (fs.existsSync(path.dirname(webCopy))) {
	fs.copyFileSync(outFile, webCopy);
	console.log(`Копия для скачивания: ${path.relative(process.cwd(), webCopy)}`);
}
