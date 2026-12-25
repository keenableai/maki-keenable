local API = "https://api.keenable.ai/v1"
local TIMEOUT_SECS = 30
local DEFAULT_NUM_RESULTS = 8
local MAX_NUM_RESULTS = 20
-- JSON null reads as nil, so truthiness checks on fields work.
local DECODE_OPTS = { luanil = { object = true, array = true } }

local truncate = require("maki.truncate")
local ToolView = require("maki.tool_view")
local output_limits = require("maki.output_limits")

local opts = maki.api.register_options(output_limits.extend({}))

local function trim(s)
  return (tostring(s or ""):match("^%s*(.-)%s*$"))
end

local function fail(msg)
  return { llm_output = "error: " .. msg, is_error = true }
end

local function error_reason(resp, data)
  if type(data) ~= "table" then
    return resp.body:sub(1, 200)
  end
  local reason = tostring(data.message or data.error or "unknown error")
  if data.fix then
    reason = reason .. ". " .. tostring(data.fix)
  end
  return reason
end

-- With KEENABLE_API_KEY the keyed endpoint is used, without it the public one.
-- A rejected key is reported and never retried without the key.
local function request(method, path, query, payload)
  local headers = { ["Accept"] = "application/json", ["X-Keenable-Title"] = "Maki" }
  local key = trim(maki.uv.os_getenv("KEENABLE_API_KEY"))
  if key ~= "" then
    headers["X-API-Key"] = key
  else
    path = path .. "/public"
  end

  local body
  if payload then
    local encoded, encode_err = maki.json.encode(payload)
    if not encoded then
      return nil, "failed to encode request: " .. tostring(encode_err)
    end
    body = encoded
    headers["Content-Type"] = "application/json"
  end

  local resp, err = maki.net.request(API .. path .. (query or ""), {
    method = method,
    headers = headers,
    body = body,
    timeout = TIMEOUT_SECS,
  })
  if not resp then
    return nil, tostring(err)
  end
  local data = maki.json.decode(resp.body, DECODE_OPTS)
  if resp.status < 200 or resp.status >= 300 then
    return nil, ("Keenable HTTP %d: %s"):format(resp.status, error_reason(resp, data))
  end
  if type(data) ~= "table" then
    return nil, "Keenable returned invalid JSON"
  end
  return data
end

local function url_encode(s)
  return (s:gsub("[^%w%-%._~]", function(c)
    return ("%%%02X"):format(c:byte())
  end))
end

local function date_of(item)
  return type(item.published_at) == "string" and item.published_at:match("^%d%d%d%d%-%d%d%-%d%d") or nil
end

local function format_results(results)
  local out = {}
  for i, r in ipairs(results) do
    local lines = { ("%d. %s"):format(i, r.title or r.url or "untitled"), r.url or "" }
    local date = date_of(r)
    if date then
      table.insert(lines, "Published: " .. date)
    end
    if r.snippet and r.snippet ~= "" then
      table.insert(lines, r.snippet)
    end
    table.insert(out, table.concat(lines, "\n"))
  end
  return table.concat(out, "\n\n")
end

local function format_page(page, url)
  local lines = { "# " .. (page.title or url), page.url or url }
  local date = date_of(page)
  if date then
    table.insert(lines, "Published: " .. date)
  end
  return table.concat(lines, "\n") .. "\n\n" .. page.content
end

local function view_opts(ctx)
  local lines = ctx:tool_output_lines()
  return { max_lines = (lines and lines.web) or 3, keep = "head" }
end

local function restore(_input, output, _is_error, ctx)
  return ToolView.restore(output, view_opts(ctx))
end

local function answer(text, ctx)
  local max_lines, max_bytes = output_limits.resolve(opts, ctx)
  return {
    llm_output = truncate(text, max_lines, max_bytes),
    body = ToolView.restore(text, view_opts(ctx)),
  }
end

local AUDIENCES = { "main", "research_sub", "general_sub", "interpreter" }

maki.api.register_tool({
  name = "web_search",
  kind = "fetch",
  description = "Search the web with Keenable. Returns titles, URLs, dates and text snippets.\n\n"
    .. "- Use for current events, documentation, APIs, or anything not in local files.\n"
    .. "- Prefer specific queries. For recent topics, use today's date (see Environment).\n"
    .. "- Read a result in full with web_fetch.",
  schema = {
    type = "object",
    properties = {
      query = { type = "string", description = "Search query", required = true },
      num_results = {
        type = "integer",
        description = ("Number of results, 1-%d (default %d)"):format(MAX_NUM_RESULTS, DEFAULT_NUM_RESULTS),
      },
      site = { type = "string", description = "Only return results from this domain, e.g. docs.rs" },
    },
  },
  permission = "net",
  permission_scopes = "query",
  audiences = AUDIENCES,
  header = function(input)
    return input.query
  end,
  restore = restore,
  handler = function(input, ctx)
    local query = trim(input.query)
    if query == "" then
      return fail("query is required")
    end
    local count = math.floor(tonumber(input.num_results) or DEFAULT_NUM_RESULTS)
    local site = trim(input.site)
    local data, err = request("POST", "/search", nil, {
      query = query,
      max_results = math.max(1, math.min(MAX_NUM_RESULTS, count)),
      site = site ~= "" and site or nil,
    })
    if not data then
      return fail(err)
    end
    if type(data.results) ~= "table" or #data.results == 0 then
      return answer("No results found", ctx)
    end
    return answer(format_results(data.results), ctx)
  end,
})

maki.api.register_tool({
  name = "web_fetch",
  kind = "fetch",
  description = "Read a public web page as markdown with Keenable.",
  schema = {
    type = "object",
    properties = {
      url = { type = "string", description = "Full http:// or https:// URL", required = true },
    },
  },
  permission = "net",
  permission_scopes = "url",
  audiences = AUDIENCES,
  header = function(input)
    return input.url
  end,
  restore = restore,
  handler = function(input, ctx)
    local url = trim(input.url)
    if not url:match("^https?://[^%s/]") then
      return fail("url must start with http:// or https://")
    end
    local data, err = request("GET", "/fetch", "?url=" .. url_encode(url))
    if not data then
      return fail(err)
    end
    if type(data.content) ~= "string" or data.content == "" then
      return fail("the page has no readable content")
    end
    return answer(format_page(data, url), ctx)
  end,
})
