local REQUEST_TIMEOUT_SECS = 25
local DEFAULT_NUM_RESULTS = 8
-- Null fields read as absent: `data.error or data.message` and friends test truthiness.
local DECODE_OPTS = { luanil = { object = true, array = true } }

local searxng = require("searxng")
local NOT_AN_OBJECT_MSG = require("constants").NOT_AN_OBJECT_MSG
local truncate = require("maki.truncate")
local ToolView = require("maki.tool_view")
local output_limits = require("maki.output_limits")

local opts = maki.api.register_options(output_limits.extend({
  searxng_base_url = {
    default = "",
    type = "string",
    desc = "SearXNG instance URL; falls back to the `SEARXNG_BASE_URL` env var. A LAN instance also needs its host in `net.allowed_private_hosts`. Its `num_results` is capped by the instance page size.",
  },
  max_response_bytes = {
    default = 5 * 1024 * 1024,
    min = 1024,
    desc = "Stop reading a response after this many bytes, at most 64 MiB.",
  },
}))

local function web_view_opts(ctx)
  local tol = ctx:tool_output_lines()
  return { max_lines = (tol and tol.web) or 3, keep = "head" }
end

-- Request gate: a failed request or a non-2xx answer becomes an error
-- string, with the server's own reason: what `describe_error` reads out of
-- the body, or failing that a body preview.
local function fetch(url, req_opts, describe_error)
  local resp, err = maki.net.request(url, req_opts)
  if not resp then
    return nil, tostring(err)
  end
  if resp.status < 200 or resp.status >= 300 then
    local reason = describe_error and describe_error(resp.body) or resp.body:sub(1, 200)
    return nil, "HTTP " .. tostring(resp.status) .. ": " .. reason
  end
  return resp
end

local function search(query, num_results, time_range)
  local base = searxng.resolve_base(
    opts.searxng_base_url,
    maki.uv.os_getenv("SEARXNG_BASE_URL")
  )
  local url, url_err = searxng.search_url(base, query, time_range)
  if not url then
    return nil, url_err
  end
  local resp, err = fetch(url, {
    headers = { ["Accept"] = "application/json" },
    timeout = REQUEST_TIMEOUT_SECS,
    max_bytes = opts.max_response_bytes,
  })
  if not resp then
    return nil, err
  end
  local data, decode_err = maki.json.decode(resp.body, DECODE_OPTS)
  if type(data) ~= "table" then
    -- format=json disabled answers 200 + html; the preview is the clue.
    return nil,
      "SearXNG returned invalid JSON: "
        .. (decode_err or NOT_AN_OBJECT_MSG)
        .. " (body: "
        .. resp.body:sub(1, 200)
        .. ")"
  end
  return searxng.format_results(data, num_results)
end

maki.api.register_tool({
  name = "websearch",
  kind = "fetch",
  description = "Search the web for real-time information using SearXNG.\n\n"
    .. "For time-sensitive queries, use today's date (see Environment).\n\n"
    .. "- Use for current events, documentation, APIs, or anything not in local files.\n"
    .. "- Prefer specific, targeted queries over broad ones.\n"
    .. "- Results include page titles, URLs, and content snippets.",

  schema = {
    type = "object",
    properties = {
      query = { type = "string", description = "Search query", required = true },
      num_results = {
        type = "integer",
        description = "Number of results to return (default " .. DEFAULT_NUM_RESULTS .. ")",
      },
      time_range = {
        type = "string",
        enum = { "day", "week", "month", "year" },
        description = "Only results from the past day, week, month, or year",
      },
    },
  },
  permission = "net",
  permission_scopes = "query",
  -- research/general included so subagents keep web search now that the
  -- interpreter only exposes tools the host audience could see itself.
  audiences = { "main", "research_sub", "general_sub", "interpreter" },

  header = function(input)
    return input.query
  end,

  restore = function(_input, output, _is_error, ctx)
    return ToolView.restore(output, web_view_opts(ctx))
  end,

  handler = function(input, ctx)
    local query = input.query
    if not query then
      return { llm_output = "error: query is required", is_error = true }
    end

    local num_results = math.max(1, input.num_results or DEFAULT_NUM_RESULTS)

    local text, err = search(query, num_results, input.time_range)
    if not text then
      return { llm_output = "error: " .. tostring(err), is_error = true }
    end

    local max_lines, max_bytes = output_limits.resolve(opts, ctx)
    return {
      llm_output = truncate(text, max_lines, max_bytes),
      body = ToolView.restore(text, web_view_opts(ctx)),
    }
  end,
})
