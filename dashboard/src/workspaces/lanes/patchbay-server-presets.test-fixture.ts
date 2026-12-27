/** Read the shipped TOML inputs for dashboard transport fixtures. Production
 * parsing/graph validation and real routing are exercised by test_patchbay_templates. */
import { execFileSync } from 'node:child_process'
import { resolve } from 'node:path'
import type { PatchbayTemplate } from '../../patchbay/patchbay-model'
import { resolvePatchbayPresets, findPatchbayPreset as find } from './patchbay-presets'

const directory = resolve(process.cwd(), '../config/patch-templates')
export const shippedPatchTemplates: readonly PatchbayTemplate[] = JSON.parse(execFileSync('python3', ['-c', `
import json, pathlib, sys, tomllib
result = []
root = pathlib.Path(sys.argv[1])
# A template is <id>.toml, or <id>/patch.toml beside the groups it carries.
files = [(p.stem, p) for p in root.glob('*.toml')] + [(p.parent.name, p) for p in root.glob('*/patch.toml')]
for template_id, path in sorted(files):
    data = tomllib.loads(path.read_text())
    header = data['patch']
    utilities = []
    for utility in data.get('utilities', []):
        row = dict(id=utility['id'], kind=utility['kind'].upper(),
            gate=utility.get('gate'), branches=utility.get('branches', []))
        if 'preset' in utility:
            row['fusionPreset'] = utility['preset']
        if 'seat' in utility:
            row['fusionMember'] = utility['seat']
        if utility['kind'] in ('fusion_panel', 'fusion_judge', 'fusion_final'):
            row['modelSeat'] = dict(order=utility.get('order'), instructions=utility['instructions'],
                webTools=utility.get('web_tools', False), maxOutputTokens=utility.get('max_output_tokens'),
                timeoutS=utility.get('timeout_s'))
            if utility['kind'] == 'fusion_final':
                row['modelSeat']['minAnswered'] = utility.get('min_answered', 1)
        utilities.append(row)
    walks = [dict(id=w['id'], keeper=w['keeper'], tools=w.get('tools', []),
        memory=w.get('memory', 'none'), instructions=w.get('instructions', ''), review=w.get('review') or None) for w in data.get('walks', [])]
    cables = [dict(id=c['id'], fromJack=c['from'], toJack=c['to'],
        wake=c.get('wake','now').upper(), whenFilter=c.get('when','any'),
        excludeActor=c.get('exclude_actor',False), gate=c.get('gate'), review=c.get('review') or None)
        for c in data.get('cables', [])]
    patch = dict(id=template_id, name=header['name'], description=header.get('description',''),
        enabled=header.get('enabled',True), operatorAuthority=header.get('operator_authority',False),
        archetype=header.get('archetype'), cover=header.get('cover'), toml=path.read_text(),
        utilities=utilities,walks=walks,cables=cables)
    if 'mounted' in header:
        patch['mounted'] = header['mounted']
    groups = []
    card = None
    if path.name == 'patch.toml':
        card_path = path.parent / 'card.toml'
        if card_path.exists():
            # As the server reads card.toml: texts are trimmed, closed names are kept as written.
            fields = tomllib.loads(card_path.read_text())['card']
            card = dict(order=fields['order'], category=fields['category'],
                shortLabel=fields['short_label'].strip(), summary=fields['summary'].strip(),
                outputBinding=fields.get('output_binding'))
        for group_path in sorted((path.parent / 'groups').glob('*.toml')):
            group = tomllib.loads(group_path.read_text())
            header = group['group']
            # As the server reads a [check.<name>] table: argv and steps are required, and steps are trimmed.
            checks = [dict(name=name, runner=check.get('runner'), harnessSha256=check.get('harness_sha256'),
                timeoutSec=check.get('timeout_sec'), argv=check['argv'], steps=[step.strip() for step in check['steps']])
                for name, check in group.get('check', {}).items()]
            groups.append(dict(id=group_path.stem, name=header['name'],
                description=header.get('description', ''), instructions=header.get('instructions', ''),
                goals=header.get('goals', []), requiredIdentities=group.get('requires', {}).get('identity', []),
                checks=checks))
    result.append(dict(templateId=template_id,patch=patch,groups=groups,card=card))
print(json.dumps(result))
`, directory], { encoding: 'utf8' }))

export const shippedPresetTemplates = shippedPatchTemplates.filter((template) => template.card !== null)
export const PATCHBAY_PRESETS = resolvePatchbayPresets(shippedPresetTemplates)
export const findPatchbayPreset = (id: string) => find(PATCHBAY_PRESETS, id)
