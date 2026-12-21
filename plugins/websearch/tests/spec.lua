local NO_RESULTS_MSG = require("constants").NO_RESULTS_MSG

local failures = {}

local function case(name, fn)
  local ok, err = pcall(fn)
  if not ok then
    table.insert(failures, name .. ": " .. tostring(err))
  end
end

local function eq(actual, expected, msg)
  if actual ~= expected then
    error((msg or "") .. "\nexpected: " .. tostring(expected) .. "\n  actual: " .. tostring(actual))
  end
end

-- ── searxng (plain GET /search?format=json backend) ──

local searxng = require("searxng")

case("searxng_encode_param_escapes_query_chars", function()
  eq(searxng.encode_param("rust & go?"), "rust%20%26%20go%3F")
  eq(searxng.encode_param("a-b_c.~1"), "a-b_c.~1")
  -- '+' must not survive as a space alias, and reserved delimiters go too.
  eq(searxng.encode_param("a+b=c#d"), "a%2Bb%3Dc%23d")
  -- Lua patterns are byte-based, so each UTF-8 byte is escaped on its own.
  eq(searxng.encode_param("héllo"), "h%C3%A9llo")
end)

case("searxng_resolve_base_prefers_option_over_env", function()
  eq(searxng.resolve_base("https://opt.example", "https://env.example"), "https://opt.example")
end)

case("searxng_resolve_base_blank_option_falls_back_to_env", function()
  eq(searxng.resolve_base("", "https://env.example"), "https://env.example")
  -- A padded blank is truthy in lua but means "unset"; it must fall through.
  eq(searxng.resolve_base("  ", "https://env.example"), "https://env.example")
end)

case("searxng_resolve_base_trims_the_option", function()
  eq(searxng.resolve_base("  https://opt.example ", nil), "https://opt.example")
end)

case("searxng_resolve_base_both_unset_is_blank", function()
  eq(searxng.resolve_base(nil, nil), "")
  eq(searxng.resolve_base(" ", ""), "")
end)

case("searxng_search_url_builds_and_trims", function()
  eq(searxng.search_url("https://s.example/", "rust", nil), "https://s.example/search?q=rust&format=json")
  eq(
    searxng.search_url("  https://s.example// ", "a b", "week"),
    "https://s.example/search?q=a%20b&format=json&time_range=week"
  )
  local url, err = searxng.search_url("", "q", nil)
  eq(url, nil, "a blank base must not build a URL")
  assert(err:find("SEARXNG_BASE_URL", 1, true), err)
end)

case("searxng_format_results_maps_fields", function()
  local text = searxng.format_results({
    results = {
      { title = "Rust", url = "https://rust-lang.org", content = "a language" },
      { url = "https://anon.example" },
    },
  }, 5)
  assert(text:find("1. Rust\n", 1, true), text)
  assert(text:find("   https://rust-lang.org\n   a language", 1, true), text)
  assert(text:find("2. https://anon.example", 1, true), "missing title falls back to url")
end)

case("searxng_format_results_caps_at_num_results", function()
  local data = { results = {} }
  for i = 1, 10 do
    table.insert(data.results, { title = "t" .. i, url = "https://example.com/" .. i })
  end
  local text = searxng.format_results(data, 3)
  assert(text:find("3. t3", 1, true), text)
  assert(not text:find("4. t4", 1, true), "num_results must cap the list")
end)

case("searxng_format_results_skips_entries_without_url", function()
  local text = searxng.format_results(
    { results = {
      { title = "no url" },
      { title = "ok", url = "https://ok.example" },
    } },
    5
  )
  assert(not text:find("no url"), text)
  -- Unanchored count: '^' would match only the string start and pass vacuously.
  eq(select(2, text:gsub("%d+%. ", "")), 1)
end)

case("searxng_format_results_empty_is_no_results", function()
  eq(searxng.format_results({ results = {} }, 5), NO_RESULTS_MSG)
end)

case("searxng_format_results_bad_payload_is_error", function()
  local text, err = searxng.format_results({ status = "boom" }, 5)
  eq(text, nil, "a payload without a results array must not read as results")
  assert(err and #err > 0, "bad payload must carry a message")
  -- Rate-limited instances answer 200 with {"error": ...}; losing the cause
  -- would leave the model retrying blind.
  local _, why = searxng.format_results({ error = "Too many requests" }, 5)
  assert(why:find("Too many requests", 1, true), why)
end)

if #failures > 0 then
  error(#failures .. " case(s) failed:\n\n" .. table.concat(failures, "\n\n"))
end
