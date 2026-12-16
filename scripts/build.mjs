// Copies the web app into www/, which Capacitor packages into the native apps.
import { cpSync, rmSync, mkdirSync } from 'node:fs';
rmSync('www', { recursive: true, force: true });
mkdirSync('www', { recursive: true });
cpSync('web', 'www', { recursive: true });
console.log('Built www/ from web/');
