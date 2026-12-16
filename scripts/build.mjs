// Builds www/ (what Capacitor packages) from web/.
// Also bundles Capacitor's small JS runtime, which registers native plugins for the page.
import { cpSync, rmSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';

rmSync('www', { recursive: true, force: true });
mkdirSync('www', { recursive: true });
cpSync('web', 'www', { recursive: true });
cpSync('node_modules/@capacitor/core/dist/capacitor.js', 'www/capacitor.js');

const page = 'www/index.html';
const html = readFileSync(page, 'utf8');
if (!html.includes('src="capacitor.js"')) {
  writeFileSync(page, html.replace('<head>', '<head>\n<script src="capacitor.js"></script>'));
}
console.log('Built www/ from web/ (with Capacitor runtime)');
