// No synthetic projection. UI and AI must use the live transform (pan,
// rotation and zoom). Missing samples already have an explicit no-map path.
let map = require("guiTacticalMap")
let project = map?.mapPosToWorldPos
let mapPosToWorldPos = type(project) == "function" ? project : @(_point) null
return freeze({ mapPosToWorldPos })
