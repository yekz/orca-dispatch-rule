const fs = require('node:fs')
const path = require('node:path')
const desktop = path.join(require('node:os').homedir(), '.dsh', 'profiles', 'desktop')
const yaml = require(path.join(desktop, 'node_modules', 'yaml'))
const rows = yaml.parse(fs.readFileSync(path.join(desktop, 'cordis.patch.yml'), 'utf8'), {logLevel:'silent'})
const wb = rows.filter(row => row.id === 'dsh-connect-workbuddy').at(-1)
const region = wb?.config?.regions?.global
const id = 'deepseek-v4.1-flash'
const model = region?.lastCatalog?.find(entry => entry.id === id)
const now = Date.now()
const promo = model?.promos?.find(p =>
    p.modelIds?.includes(id) && p.discount?.multiplier === 0 &&
    p.schedule?.validFrom <= now && now < p.schedule?.validUntil)
if (wb && !wb.disabled && region.enabledModelIds.includes(id) && model?.creditMultiplier === 0 && promo) {
    console.log(promo.schedule.validUntil)
}
