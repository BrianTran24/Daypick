// Build-time only. Windows Explorer uses the executable's icon and version metadata.
import { readFileSync, writeFileSync } from 'node:fs'
import { NtExecutable, NtExecutableResource } from 'pe-library'
import { Resource, Data } from 'resedit'
const [runtime, output, icon, version] = process.argv.slice(2)
const exe = NtExecutable.from(readFileSync(runtime), { ignoreCert: true })
const res = NtExecutableResource.from(exe)
const group = Resource.IconGroupEntry.fromEntries(res.entries)[0]
const images = Data.IconFile.from(readFileSync(icon)).icons.map((i) => i.data)
Resource.IconGroupEntry.replaceIconsForResource(res.entries, group.id, group.lang, images)
const info = Resource.VersionInfo.fromEntries(res.entries)[0]
const [major, minor, patch] = version.split('.').map(Number)
info.setFileVersion(major, minor, patch, 0, 1033)
info.setProductVersion(major, minor, patch, 0, 1033)
info.setStringValues(
  { lang: 1033, codepage: 1200 },
  {
    ProductName: 'Daypick',
    FileDescription: 'Daypick',
    OriginalFilename: 'Daypick.exe',
    InternalName: 'Daypick',
    CompanyName: 'Daypick',
  },
)
info.outputToResourceEntries(res.entries)
res.outputResource(exe)
writeFileSync(output, Buffer.from(exe.generate()))
