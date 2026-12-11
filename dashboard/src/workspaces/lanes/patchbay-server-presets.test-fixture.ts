/** Read the shipped TOML inputs for dashboard transport fixtures. Production
 * parsing/graph validation and real routing are exercised by test_patchbay_templates. */
import { execFileSync } from 'node:child_process'
import { resolve } from 'node:path'
import type { PatchbayTemplate } from './patchbay-model'
import { PATCHBAY_PRESET_CATALOG, resolvePatchbayPresets, findPatchbayPreset as find } from './patchbay-presets'

const directory = resolve(process.cwd(), '../config/patch-templates')
const templates: readonly PatchbayTemplate[] = JSON.parse(execFileSync('python3', ['-c', `
import json, pathlib, sys, tomllib
result = []
for path in sorted(pathlib.Path(sys.argv[1]).glob('*.toml')):
    data = tomllib.loads(path.read_text())
    header = data['patch']
    utilities = []
    for utility in data.get('utilities', []):
        utilities.append(dict(id=utility['id'], kind=utility['kind'].upper(),
            slots=utility.get('slots', []), gate=utility.get('gate'),
            branches=utility.get('branches', []),
            joinProgress=[]))
    cables = [dict(id=c['id'], fromJack=c['from'], toJack=c['to'],
        wake=c.get('wake','now').upper(), whenFilter=c.get('when','any'),
        excludeActor=c.get('exclude_actor',False), gate=c.get('gate'), lastDigest=None)
        for c in data.get('cables', [])]
    patch = dict(id=path.stem, name=header['name'], description=header.get('description',''),
        enabled=header.get('enabled',True), operatorAuthority=header.get('operator_authority',False),
        archetype=header.get('archetype'), cover=header.get('cover'), toml=path.read_text(),
        utilities=utilities,cables=cables,inserts=[])
    result.append(dict(templateId=path.stem,patch=patch))
print(json.dumps(result))
`, directory], { encoding: 'utf8' }))

const catalogIds = new Set(PATCHBAY_PRESET_CATALOG.map((metadata) => metadata.id))
export const shippedPresetTemplates = templates.filter((template) => catalogIds.has(template.templateId))
export const PATCHBAY_PRESETS = resolvePatchbayPresets(shippedPresetTemplates)
export const findPatchbayPreset = (id: string) => find(PATCHBAY_PRESETS, id)
