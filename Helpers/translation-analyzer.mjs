import fs from 'fs';
import path from 'path';

/**
 * Translation Audit Analyzer for SonVuDev-Upload
 * Implements Enterprise Level 5 standards for localization validation.
 */
export function auditTranslations(projectRoot) {
    const i18nPath = path.join(projectRoot, 'public/i18n.js');
    const pagesPath = path.join(projectRoot, 'src/pages.js');
    
    if (!fs.existsSync(i18nPath) || !fs.existsSync(pagesPath)) {
        throw new Error('Critical files missing: public/i18n.js or src/pages.js');
    }

    const i18nContent = fs.readFileSync(i18nPath, 'utf8');
    const pagesContent = fs.readFileSync(pagesPath, 'utf8');

    const dict = extractDict(i18nContent);
    const copy = extractCopy(pagesContent);
    const usedKeys = scanForUsedKeys(projectRoot, Object.keys(dict.vi || {}).concat(Object.keys(dict.en || {})));

    const results = {
        parity: [],
        consistency: [],
        orphans: [],
        leaks: []
    };

    const viKeys = Object.keys(dict.vi || {});
    const enKeys = Object.keys(dict.en || {});
    
    enKeys.forEach(k => {
        if (!viKeys.includes(k)) results.parity.push({ key: k, type: 'MISSING_VI' });
    });
    viKeys.forEach(k => {
        if (!enKeys.includes(k)) results.parity.push({ key: k, type: 'MISSING_EN' });
    });

    Object.entries(copy.vi || {}).forEach(([k, v]) => {
        if (k === 'categories' || k === 'badges') return;
        if (!dict.vi[k]) {
            results.consistency.push({ key: k, type: 'MISSING_IN_DICT_VI' });
        } else if (dict.vi[k] !== v) {
            results.consistency.push({ key: k, type: 'MISMATCH_VI', expected: dict.vi[k], actual: v });
        }
    });

    Object.entries(copy.en || {}).forEach(([k, v]) => {
        if (k === 'categories' || k === 'badges') return;
        if (!dict.en[k]) {
            results.consistency.push({ key: k, type: 'MISSING_IN_DICT_EN' });
        } else if (dict.en[k] !== v) {
            results.consistency.push({ key: k, type: 'MISMATCH_EN', expected: dict.en[k], actual: v });
        }
    });

    const allDictKeys = new Set([...viKeys, ...enKeys]);
    allDictKeys.forEach(k => {
        if (!usedKeys.has(k)) {
            results.orphans.push(k);
        }
    });

    return results;
}

function extractDict(content) {
    const dict = {};
    const dictMatch = /const DICT = \{([\s\S]*?)\n\};\n/.exec(content);
    if (!dictMatch) return dict;
    const dictBody = dictMatch[1];
    const langRegex = /(\bvi\b|\ben\b):\s*\{([\s\S]*?)\n\s*\}/g;
    let match;
    while ((match = langRegex.exec(dictBody)) !== null) {
        const lang = match[1];
        const body = match[2];
        const keys = {};
        const entryRegex = /'([^']+)':\s*([^,]+),/g;
        let entryMatch;
        while ((entryMatch = entryRegex.exec(body)) !== null) {
            let val = entryMatch[2].trim();
            if ((val.startsWith("'") && val.endsWith("'")) || (val.startsWith('"') && val.endsWith('"'))) {
                val = val.slice(1, -1);
            }
            keys[entryMatch[1]] = val;
        }
        dict[lang] = keys;
    }
    return dict;
}

function extractCopy(content) {
    const copy = {};
    const regex = /export const (COPY_VI|COPY_EN) = \{([\s\S]*?)\n\};/g;
    let match;
    while ((match = regex.exec(content)) !== null) {
        const lang = match[1] === 'COPY_VI' ? 'vi' : 'en';
        const body = match[2];
        const keys = {};
        const entryRegex = /'([^']+)':\s*([^,]+),/g;
        let entryMatch;
        while ((entryMatch = entryRegex.exec(body)) !== null) {
            let val = entryMatch[2].trim();
            if ((val.startsWith("'") && val.endsWith("'")) || (val.startsWith('"') && val.endsWith('"'))) {
                val = val.slice(1, -1);
            }
            keys[entryMatch[1]] = val;
        }
        copy[lang] = keys;
    }
    return copy;
}

function scanForUsedKeys(projectRoot, keysToFind) {
    const usedKeys = new Set();
    const searchDirs = [path.join(projectRoot, 'public'), path.join(projectRoot, 'src')];
    
    const walk = (dir) => {
        if (!fs.existsSync(dir)) return;
        const files = fs.readdirSync(dir);
        for (const file of files) {
            const fullPath = path.join(dir, file);
            if (fs.statSync(fullPath).isDirectory()) {
                if (file !== 'locales' && file !== 'node_modules') walk(fullPath);
            } else if (file.endsWith('.html') || file.endsWith('.js') || file.endsWith('.mjs')) {
                const content = fs.readFileSync(fullPath, 'utf8');
                for (const key of keysToFind) {
                    const quotes = ["'", '"'];
                    for (const q of quotes) {
                        const searchStr = `${q}${key}${q}`;
                        let pos = content.indexOf(searchStr);
                        while (pos !== -1) {
                            const nextCharPos = pos + searchStr.length;
                            let isDefinition = false;
                            for (let i = nextCharPos; i < content.length && content[i] === ' '; i++) {
                                if (content[i] === ':') {
                                    isDefinition = true;
                                    break;
                                }
                            }
                            if (!isDefinition) {
                                usedKeys.add(key);
                                break;
                            }
                            pos = content.indexOf(searchStr, pos + 1);
                        }
                    }
                    if (content.includes(`data-i18n="` + key + '"`) || 
                        content.includes(`data-i18n-attr="` + key + '"`) || 
                        content.includes(`data-i18n-attr="`) {
                        if (content.includes(`:${key}"`)) {
                            usedKeys.add(key);
                        }
                    }
                }
            }
        }
    };
    
    searchDirs.forEach(walk);

    // pages.js uses dictionary keys as metadata for navigation/products.
    const pagesPath = path.join(projectRoot, 'src', 'pages.js');
    if (fs.existsSync(pagesPath)) {
        const content = fs.readFileSync(pagesPath, 'utf8');
        for (const key of keysToFind) {
            if (content.includes(key)) {
                usedKeys.add(key);
            }
        }
    }

    // i18n.js contains DICT itself, so only count usages outside the DICT block.
    const i18nPath = path.join(projectRoot, 'public', 'i18n.js');
    if (fs.existsSync(i18nPath)) {
        const content = fs.readFileSync(i18nPath, 'utf8');
        const dictMatch = /const DICT = \{([\s\S]*?)\n\};\n/.exec(content);
        const rest = dictMatch ? content.slice(dictMatch.index + dictMatch[0].length) : '';
        for (const key of keysToFind) {
            if (rest.includes(key)) {
                usedKeys.add(key);
            }
        }
    }

    return usedKeys;
}

if (process.argv[1] && process.argv[1].endsWith('translation-analyzer.mjs')) {
    const projectRoot = process.argv[2];
    if (!projectRoot) {
        console.error('Usage: node translation-analyzer.mjs <projectRoot>');
        process.exit(1);
    }
    try {
        const report = auditTranslations(projectRoot);
        console.log(JSON.stringify(report, null, 2));
    } catch (e) {
        console.error('Audit failed:', e.message);
        process.exit(1);
    }
}
