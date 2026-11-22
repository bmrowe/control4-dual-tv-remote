-- The Dual TV Remote's app lists: parsing a TV's reply and merging both TVs.
--
-- Run from the driver root:
--   make test

local T = require("testlib")
local apps = require("dualtv.apps")

T.section("parse")
T.eq("split, trimmed, de-duplicated", apps.parse(" Netflix |YouTube|netflix||"), { "Netflix", "YouTube" })
T.eq("commas dropped", apps.parse("Hulu, Live TV"), { "Hulu Live TV" })
T.eq("nil", apps.parse(nil), {})

T.section("merge")
T.eq(
  "union, sorted case-insensitively, first spelling wins",
  apps.merge({ "YouTube", "DIRECTV STREAM", "NBA" }, { "nba", "Netflix", "apple tv" }),
  { "apple tv", "DIRECTV STREAM", "NBA", "Netflix", "YouTube" }
)
T.eq("nil lists", apps.merge(nil, { "Netflix" }), { "Netflix" })

T.section("find")
T.eq(
  "case-insensitive, returns the list's spelling",
  apps.find({ "DIRECTV STREAM" }, "directv stream"),
  "DIRECTV STREAM"
)
T.eq("missing", apps.find({ "Netflix" }, "Hulu"), nil)
T.eq("empty name", apps.find({ "Netflix" }, ""), nil)

T.finish()
