-- Feedback on subtitles (API since 2026-11-23): rating after watching, the
-- Rate window (rating, thanks, reports, a file by its MD5), the user's own
-- ratings in the result rows. Answers recorded from the development API
-- (tests/fixtures/raw/rating_*, thanks_*, report_*, feedback_*).
local H = ...
local describe, it, eq, ok, has, lacks = H.describe, H.it, H.eq, H.ok, H.has, H.lacks
local api, json = H.fake_api, H.json

local API = "api.opensubtitles.com/api/v1"
local BUNNY = 4224334 -- first row of the recorded search: Big Buck Bunny (2008), file 4311373
local PAGE = "https://www.opensubtitles.com/en/subtitles/big_buck_bunny" -- its page (the result's url)
local function linked(text) return "<a href='" .. PAGE .. "'>" .. text .. "</a>" end

-- A video playing, a search made, the server answering the feedback calls.
-- o.routes: { ["PUT /subtitles/rating"] = fixture name or function(req) }
local function launch(o)
  o = o or {}
  local dir = H.tmpdir()
  local media = "file://" .. H.video(dir, "Big.Buck.Bunny.2008.mkv", 200000)
  -- the system's file picker: none, unless a test gives one (o.popen)
  local popen = o.popen or function(cmd) if cmd:find("^command %-v") then return "" end end
  local env = H.launch({ media = media, login = o.login, config = o.config, popen = popen, macos = o.macos })
  local sent = {}
  env.sent, env.dir_video = sent, dir
  local function route(key, fixture)
    env.server:on(key, function(req)
      sent[#sent + 1] = { key = key, path = req.path, query = req.query, raw_query = req.raw_query,
                          body = req.body and req.body ~= "" and json.decode(req.body) or nil,
                          problems = req.problems }
      if type(fixture) == "function" then return fixture(req) end
      return api.fixture(fixture)
    end)
  end
  local routes = {
    ["GET /subtitles/feedback"] = "feedback_none",
    ["PUT /subtitles/rating"] = "rating_saved",
    ["DELETE /subtitles/rating"] = "rating_deleted",
    ["PUT /subtitles/thanks"] = "thanks_saved",
    ["DELETE /subtitles/thanks"] = "thanks_deleted",
    ["POST /subtitles/reports"] = "report_flag",
    ["GET /infos/report_reasons"] = "report_reasons_en",
  }
  for key, fixture in pairs(o.routes or {}) do routes[key] = fixture end
  for key, fixture in pairs(routes) do
    local method, path = key:match("^(%u+) (.*)$")
    route(method .. " " .. API .. path, fixture)
  end
  if env.ui().title:find("Configuration") then trigger_menu(1) end
  env.ui():_at(2, 1, "text_input"):set_text("big buck bunny")
  env.ui():_button("Search$"):_click()
  return env
end

local function last(env, key)
  for i = #env.sent, 1, -1 do
    if env.sent[i].key:find(key, 1, true) then return env.sent[i] end
  end
end

local function calls(env, key)
  local n = 0
  for _, s in ipairs(env.sent) do
    if s.key:find(key, 1, true) then n = n + 1 end
  end
  return n
end

-- Download row 1 (Big Buck Bunny) into the playing video
local function download(env)
  env.results():_select(1)
  env.ui():_button("Download"):_click()
end

-- The film got this far; VLSub's window opened again
local function watched(env, position)
  env.vlc._vars.position = position
  trigger_menu(1)
end

local function question(env)
  local d = env.ui()
  local label = d:_at(1, 12, "label")
  if not label then return nil end
  return { text = label.text, rating = d:_at(1, 13, "dropdown"), sync = d:_at(2, 13, "dropdown"),
           send = d:_at(4, 13, "button"), more = d:_at(5, 13, "button"), not_now = d:_at(6, 13, "button") }
end

local function rate_window(env)
  env.ui():_button("^Rate$"):_click()
  local d = env.ui()
  return {
    target = d:_at(2, 1, "label"), path = d:_at(2, 2, "text_input"), use_file = d:_at(4, 2, "button"),
    choose = d:_at(2, 2, "button"),
    rating = d:_at(2, 3, "dropdown"), sync = d:_at(2, 4, "dropdown"),
    send = d:_at(2, 5, "button"), remove = d:_at(3, 5, "button"),
    thank = d:_at(2, 6, "button"), unthank = d:_at(3, 6, "button"),
    reason = d:_at(2, 7, "dropdown"), comment = d:_at(2, 8, "text_input"), report = d:_at(4, 8, "button"),
    status = d:_at(1, 9, "label"), ask = d:_at(1, 11, "button"), back = d:_at(4, 11, "button"),
  }
end

describe("feedback: asked after watching", function()
  it("a film watched with a downloaded subtitle: the main window asks once, Send rates it", function()
    local env = launch()
    download(env)
    eq(question(env), nil, "not before the film is watched")
    watched(env, 0.8)
    local q = question(env)
    ok(q, "the question")
    eq(q.text, "You watched " .. linked("Big Buck Bunny (2008)") .. " with these subtitles - how were they?")
    q.send:_click()
    has(env.message(), "Choose a rating first.")
    eq(calls(env, "PUT"), 0)
    q.rating:_choose_text("Good")
    q.sync:_choose_text("too late")
    q.send:_click()
    local req = last(env, "PUT " .. API .. "/subtitles/rating")
    eq(req.problems, {})
    eq(req.body.subtitle, { subtitle_id = BUNNY })
    eq({ req.body.rating, req.body.sync, req.body.watched_ratio }, { 4, "late", 0.8 })
    eq(req.body.video.moviebytesize, 200000)
    eq(#req.body.video.moviehash, 16)
    has(req.body.client, "VLSub")
    has(env.message(), "Thank you! Your rating is saved. " .. linked("Big Buck Bunny (2008)"))
    eq(question(env), nil, "asked once")
    trigger_menu(1)
    eq(question(env), nil, "and not again")
  end)

  it("the saved token refused (401, e.g. expired): logs in again and sends once more", function()
    local env
    local function needs_token(fixture)
      return function(req)
        if req.headers["authorization"] ~= "Bearer " .. env.server.token then
          return api.response(401, { message = "You cannot consume this service", status = 401 })
        end
        return api.fixture(fixture)
      end
    end
    env = launch({ routes = { ["PUT /subtitles/rating"] = needs_token("rating_saved") } })
    download(env)
    watched(env, 0.9)
    env.server.token = "rotated-server-side"
    local logins = #env.server:seen("POST " .. API .. "/login")
    local q = question(env)
    q.rating:_choose_text("Excellent")
    q.send:_click()
    eq(#env.server:seen("POST " .. API .. "/login"), logins + 1, "one new login")
    eq(calls(env, "PUT " .. API .. "/subtitles/rating"), 2, "refused + sent again")
    has(env.message(), "Thank you! Your rating is saved.")
  end)

  it("refused again after a new login: says so, no loop", function()
    local env = launch({ routes = { ["PUT /subtitles/rating"] = function()
      return api.response(401, { message = "Unauthorized", status = 401 })
    end } })
    download(env)
    watched(env, 0.9)
    local q = question(env)
    q.rating:_choose_text("Excellent")
    q.send:_click()
    eq(calls(env, "PUT " .. API .. "/subtitles/rating"), 2)
    has(env.message(), "Log in to rate")
  end)

  it("not watched far enough: no question", function()
    local env = launch()
    download(env)
    watched(env, 0.4)
    eq(question(env), nil)
  end)

  it("the furthest point counts, written down as the film plays", function()
    local env = launch()
    download(env)
    env.vlc._vars.position = 0.75
    playing_changed()
    env.vlc._vars.position = 0.1 -- went back to the start
    trigger_menu(1)
    ok(question(env), "75 % was reached")
    local stored = json.decode(H.read_file(env.dir .. "/vlsub_feedback.json"))
    eq(stored.records[1].subtitle_id, BUNNY)
    eq(stored.records[1].position, 0.75)
  end)

  it("another film playing: the time since loading decides (most of the film, up to 3 days)", function()
    local env = launch()
    download(env)
    env.play("file:///films/Other.Film.2001.mkv")
    local record = H.find_local("Feedback").data.records[1]
    record.loaded_at = os.time() - 300 -- the mock's films last 600 s
    trigger_menu(1)
    eq(question(env), nil, "half of it")
    record.loaded_at = os.time() - 500
    trigger_menu(1)
    ok(question(env), "most of it")
    record.loaded_at = os.time() - 4 * 24 * 3600
    trigger_menu(1)
    eq(question(env), nil, "too long ago")
  end)

  it("Not now three times: VLSub stops asking and says where to turn it back on", function()
    local env = launch()
    local Feedback = H.find_local("Feedback")
    for round = 1, 3 do
      download(env)
      watched(env, 0.9)
      ok(question(env), "round " .. round)
      question(env).not_now:_click()
      eq(question(env), nil)
      env.vlc._vars.position = 0
      Feedback.data.records[#Feedback.data.records].done = true
    end
    has(env.message(), "VLSub will not ask any more. Turn it back on in the Rate window.")
    eq(env.saved_config().askFeedback, false)
    eq(calls(env, "PUT"), 0, "nothing sent")
    download(env)
    watched(env, 0.9)
    eq(question(env), nil, "off")
    local w = rate_window(env)
    eq(w.ask.text, "Ask after watching: off")
    w.ask:_click()
    eq(w.ask.text, "Ask after watching: on")
    eq(env.saved_config().askFeedback, true)
    w.back:_click()
    ok(question(env), "asked again")
  end)

  it("More... opens the Rate window for that subtitle", function()
    local env = launch()
    download(env)
    watched(env, 0.9)
    question(env).more:_click()
    local d = env.ui()
    has(d.title, "Rate subtitles")
    eq(d:_at(2, 1, "label").text, linked("Big Buck Bunny (2008) - big_buck_bunny"))
  end)

  it("without an account nothing is asked, and Rate says what to do", function()
    local env = launch({ login = false })
    env.server.requests = {}
    eq(question(env), nil)
    env.ui():_button("^Rate$"):_click()
    has(env.message(), "Log in to rate: enter username and password in Config, then Save.")
    eq(calls(env, "/subtitles/feedback"), 0, "no own ratings looked up without a login")
  end)

  it("an AI translation made on demand is not remembered", function()
    local env = launch()
    local note = H.find_local("Feedback")
    feedback_note_loaded({ OnDemand = true, SubtitleID = "123456789012345678901234567890123" })
    eq(note.load().records, {})
  end)
end)

describe("feedback: your own ratings in the results", function()
  it("one request for the listed subtitles; rows show ★ and ♥", function()
    local env = launch({ routes = { ["GET /subtitles/feedback"] = function()
      return api.response(200, { data = {
        { subtitle_id = BUNNY, your_rating = 4, your_thanks = true },
        { subtitle_id = 9891701, your_rating = nil, your_thanks = false } } })
    end } })
    local req = last(env, "/subtitles/feedback")
    local ids = {}
    for id in req.query.subtitle_ids:gmatch("%d+") do ids[#ids + 1] = id end
    eq(ids[1], tostring(BUNNY))
    ok(#ids <= 50, "50 at most")
    local rows = env.results().values
    has(rows[1].text, " ★4 ♥ ")
    lacks(rows[2].text, "★")
    eq(calls(env, "/subtitles/feedback"), 1)
    env.ui():_at(2, 7, "dropdown"):_choose(1) -- sorting again shows the same marks
    display_subtitles()
    eq(calls(env, "/subtitles/feedback"), 1, "asked once per search")
  end)
end)

describe("feedback: the Rate window", function()
  it("the selected result: your rating so far, then send, change, remove", function()
    local env = launch({ routes = { ["GET /subtitles/feedback"] = "feedback_rated" } })
    env.results():_select(1)
    local w = rate_window(env)
    eq(w.target.text, linked("Big Buck Bunny - big_buck_bunny"))
    eq(w.status.text, "Your rating: ★★☆☆☆ Poor") -- recorded: your_rating 2
    eq(w.rating.values[1].text, "★★☆☆☆ Poor", "the rating given is preselected")
    w.rating:_choose(5)
    w.sync:_choose_text("right")
    w.send:_click()
    local req = last(env, "PUT " .. API .. "/subtitles/rating")
    eq({ req.body.subtitle, req.body.rating, req.body.sync }, { { subtitle_id = BUNNY }, 5, "good" })
    eq(req.body.watched_ratio, nil, "a search result: nothing known about watching")
    eq(w.status.text, "Your rating: ★★★★★ Excellent")
    w.remove:_click()
    req = last(env, "DELETE")
    eq(req.path, "/api/v1/subtitles/rating")
    eq(req.raw_query, "subtitle_id=" .. BUNNY)
    has(env.message(), "Your rating is removed.")
    eq(w.status.text, "Not rated by you yet.")
  end)

  it("thanks and taking them back (recorded answers)", function()
    local env = launch()
    env.results():_select(1)
    local w = rate_window(env)
    w.thank:_click()
    eq(last(env, "PUT " .. API .. "/subtitles/thanks").body, { subtitle = { subtitle_id = BUNNY } })
    has(env.message(), "Thanks sent to the uploader.")
    eq(w.status.text, "You thanked the uploader.")
    w.unthank:_click()
    eq(last(env, "DELETE " .. API .. "/subtitles/thanks").raw_query, "subtitle_id=" .. BUNNY)
    has(env.message(), "Thanks taken back.")
  end)

  it("subtitles off, nothing selected: the subtitle loaded last", function()
    local env = launch()
    download(env)
    env.vlc._item._spu = -1
    env.results().selected = {}
    local w = rate_window(env)
    eq(w.target.text, linked("Big Buck Bunny (2008) - big_buck_bunny"))
  end)

  it("a page link only for an https address of the site's kind; else the name alone", function()
    local env = launch()
    download(env)
    local stored = json.decode(H.read_file(env.dir .. "/vlsub_feedback.json"))
    eq(stored.records[1].url, PAGE, "kept with the subtitle loaded")
    env.vlc._item._spu = -1 -- subtitles off: the selected result is rated
    for _, url in ipairs({ "javascript:alert(1)", "http://example.com/x", "https://x.y/a'b", "" }) do
      openSub.itemStore[1].url = url
      env.results():_select(1)
      eq(rate_window(env).target.text, "Big Buck Bunny - big_buck_bunny", url)
      trigger_menu(1)
    end
  end)

  it("nothing at all: says so, and offers the subtitle file next to the video", function()
    local env = launch()
    H.write_file(env.dir_video .. "/Big.Buck.Bunny.2008.cs.srt", "1\n00:00:01,000 --> 00:00:02,000\nAhoj\n")
    local w = rate_window(env)
    eq(w.target.text, "None chosen: select a search result, or enter a subtitle<br>file below.")
    eq(w.path:get_text(), env.dir_video .. "/Big.Buck.Bunny.2008.cs.srt")
    w.send:_click()
    has(env.message(), "Choose a subtitle first")
  end)

  it("a file named by its MD5; one the server does not know is explained (recorded 404)", function()
    local env = launch({ routes = { ["PUT /subtitles/thanks"] = "thanks_unknown_md5" } })
    local path = env.dir_video .. "/mine.srt"
    local content = "1\n00:00:01,000 --> 00:00:02,000\nThere is no spoon.\n"
    H.write_file(path, content)
    local w = rate_window(env)
    w.path:set_text(path)
    w.use_file:_click()
    eq(w.target.text, "File mine.srt")
    w.rating:_choose(4)
    w.send:_click()
    local md5 = H.real_popen('md5sum "' .. path .. '"'):read("*l"):match("^%x+")
    eq(last(env, "PUT " .. API .. "/subtitles/rating").body.subtitle, { md5 = md5 })
    w.thank:_click()
    has(env.message(),
       "This file is not on OpenSubtitles, or it was changed after the download. Rate it from the search results.")
  end)

  it("the server's refusal in its own words (recorded: own upload)", function()
    local env = launch({ routes = { ["PUT /subtitles/rating"] = "rating_own_upload" } })
    env.results():_select(1)
    local w = rate_window(env)
    w.rating:_choose(5)
    w.send:_click()
    has(env.message(), "You cannot rate your own upload")
  end)
end)

-- VLC 3 tells the selected track (spu-es), its name and language, never
-- its file (measured in VLC 3.0.16); tests/lib/mock_vlc.lua does the same.
describe("feedback: the subtitle VLC shows", function()
  it("macOS: the subtitle line is wrapped and always two lines (a label does not grow later)", function()
    local env = launch({ macos = true })
    download(env)
    env.results().selected = {}
    local text = rate_window(env).target.text
    has(text, "Playing now (Track 1 - [English]):<br>")
    env.vlc._item._spu = -1
    trigger_menu(1)
    env.results():_select(1)
    local w = rate_window(env)
    has(w.target.text, "<br>&nbsp;", "one line padded to two")
  end)

  local SRT = "1\n00:00:01,000 --> 00:00:02,000\n%s\n"

  -- a subtitle file next to the video that VLC found by itself
  local function beside(env, name, text, selected)
    local path = env.dir_video .. "/" .. name
    H.write_file(path, SRT:format(text))
    H.mock.add_track(env.vlc._item, path, selected)
    return path
  end

  local function md5(path)
    return H.real_popen('md5sum "' .. path .. '"'):read("*l"):match("^%x+")
  end

  it("the one VLSub loaded: rated by its id, with its page and the track", function()
    local env = launch()
    beside(env, "Big.Buck.Bunny.2008.cs.srt", "Ahoj")
    download(env)
    env.results().selected = {}
    local w = rate_window(env)
    eq(w.target.text, "Playing now (Track 2 - [English]):<br>" .. linked("Big Buck Bunny (2008) - big_buck_bunny"))
    eq(w.path:get_text(), env.dir_video .. "/Big.Buck.Bunny.2008.en.srt", "the file it is")
    w.rating:_choose(5)
    w.send:_click()
    eq(last(env, "PUT " .. API .. "/subtitles/rating").body.subtitle, { subtitle_id = BUNNY })
    has(env.message(), "Thank you! Your rating is saved.")
  end)

  it("before the selected search result", function()
    local env = launch()
    download(env)
    env.results():_select(2)
    has(rate_window(env).target.text, "Playing now (")
    trigger_menu(1)
    env.vlc._item._spu = -1 -- subtitles off
    env.results():_select(2)
    lacks(rate_window(env).target.text, "Playing now (")
  end)

  it("a file VLC found by itself: the one in the track's language, by its MD5", function()
    local env = launch()
    beside(env, "Big.Buck.Bunny.2008.en.srt", "Hello there friend")
    local czech = beside(env, "Big.Buck.Bunny.2008.cs.srt", "Ahoj kamarade", true)
    local w = rate_window(env)
    eq(w.target.text, "Playing now (Track 2 - [Czech]):<br>File Big.Buck.Bunny.2008.cs.srt")
    eq(w.path:get_text(), czech)
    w.thank:_click()
    eq(last(env, "PUT " .. API .. "/subtitles/thanks").body.subtitle, { md5 = md5(czech) })
  end)

  it("a track without a language: the file whose name has none", function()
    local env = launch()
    beside(env, "Big.Buck.Bunny.2008.en.srt", "Hello")
    local plain = beside(env, "Big.Buck.Bunny.2008.srt", "Plain", true)
    local w = rate_window(env)
    eq(w.target.text, "Playing now (Track 2):<br>File Big.Buck.Bunny.2008.srt")
    eq(w.path:get_text(), plain)
  end)

  it("a language VLC names in its own interface language: any file, if only one", function()
    local env = launch()
    local path = beside(env, "Big.Buck.Bunny.2008.cs.srt", "Ahoj", true)
    env.vlc._item._tracks[1].language = "Čeština" -- VLC in Czech
    env.vlc._item._info["Stream 1"] = { ["Jazyk"] = "Čeština" }
    local w = rate_window(env)
    eq(w.target.text, "Playing now (Track 1 - [Čeština]):<br>File Big.Buck.Bunny.2008.cs.srt")
    eq(w.path:get_text(), path)
  end)

  it("two files in that language: not guessed; the first is offered in the file field", function()
    local env = launch()
    local first = beside(env, "Big.Buck.Bunny.2008.a.cs.srt", "Ahoj")
    beside(env, "Big.Buck.Bunny.2008.b.cs.srt", "Nazdar", true)
    local w = rate_window(env)
    eq(w.target.text, "None chosen: select a search result, or enter a subtitle<br>file below.")
    eq(w.path:get_text(), first)
  end)

  it("a file VLSub saved, given by its path: known by its id, not by MD5", function()
    local env = launch()
    download(env)
    local saved = env.dir_video .. "/Big.Buck.Bunny.2008.en.srt"
    env.vlc._item._spu = -1
    env.results().selected = {}
    local w = rate_window(env)
    w.path:set_text(saved)
    w.use_file:_click()
    eq(w.target.text, linked("Big Buck Bunny - big_buck_bunny"))
    w.rating:_choose(3)
    w.send:_click()
    eq(last(env, "PUT " .. API .. "/subtitles/rating").body.subtitle, { subtitle_id = BUNNY })
    H.write_file(saved, SRT:format("changed by the user, timing fixed"))
    w.use_file:_click()
    eq(w.target.text, "File Big.Buck.Bunny.2008.en.srt", "changed since: by its MD5")
  end)

  it("Use this file with an empty field asks for a path", function()
    local env = launch()
    local w = rate_window(env)
    w.path:set_text("")
    w.use_file:_click()
    has(env.message(), "Enter the path of a subtitle file.")
  end)
end)

describe("feedback: reporting a problem", function()
  it("the reasons come from the API; a reason is needed, 'Other' needs a comment", function()
    local env = launch()
    env.results():_select(1)
    local w = rate_window(env)
    eq(last(env, "/infos/report_reasons").query.language, "en")
    eq(#w.reason.values, 17, "'Choose a problem...' and the 16 reasons")
    w.report:_click()
    has(env.message(), "Choose a problem first.")
    w.reason:_choose_text("^Other$")
    w.report:_click()
    has(env.message(), "Describe the problem in the comment.")
    eq(calls(env, "POST " .. API .. "/subtitles/reports"), 0)
  end)

  it("a flag (recorded answer) and a report for the moderators", function()
    local env = launch()
    env.results():_select(1)
    local w = rate_window(env)
    w.reason:_choose_text("^Sync errors$")
    w.comment:set_text("  half a second late  ")
    w.report:_click()
    eq(last(env, "POST " .. API .. "/subtitles/reports").body,
       { subtitle = { subtitle_id = BUNNY }, reason = "out_of_sync", comment = "half a second late" })
    has(env.message(), "Thank you - the problem is reported.")
    eq(w.comment:get_text(), "")
    env.server:on("POST " .. API .. "/subtitles/reports", function()
      return api.response(201, { status = "received", report_id = 77, reason = "wrong_movie", kind = "report" })
    end)
    w.reason:_choose_text("^Wrong movie$")
    w.report:_click()
    has(env.message(), "Thank you - a moderator will look at it.")
  end)

  it("in the interface language (recorded Czech list); built in when the API cannot be asked", function()
    local env = launch({ config = { interfaceLanguage = "cs" },
                         routes = { ["GET /infos/report_reasons"] = "report_reasons_cs" } })
    trigger_menu(1)
    env.results():_select(1)
    env.ui():_button("Rate$"):_click()
    eq(last(env, "/infos/report_reasons").query.language, "cs")
    has(env.ui():_at(2, 7, "dropdown").values[2].text, "Chyby synchronizace")

    local other = launch({ routes = { ["GET /infos/report_reasons"] = function() return api.response(500, {}) end } })
    other.results():_select(1)
    local w = rate_window(other)
    eq(#w.reason.values, 17)
    eq(w.reason.values[17].text, "Other")
  end)
end)

-- VLC's extension windows have no file picker; the system's is started.
describe("feedback: Choose... (the system's file picker)", function()
  local function picker(state, program)
    return function(cmd)
      state.commands[#state.commands + 1] = cmd
      if program and cmd:find("^command %-v " .. program) then return "/usr/bin/" .. program .. "\n" end
      if cmd:find("^command %-v") then return "" end
      if cmd:find("^zenity ") or cmd:find("^kdialog ") or cmd:find("^osascript ") then return state.answer end
    end
  end

  it("Linux (zenity): opens in the video's folder; the picked file is used at once", function()
    local state = { commands = {}, answer = "" }
    local env = launch({ popen = picker(state, "zenity") })
    local path = env.dir_video .. "/mine.srt"
    H.write_file(path, "1\n00:00:01,000 --> 00:00:02,000\nThere is no spoon.\n")
    local w = rate_window(env)
    eq(w.choose.text, "Choose...")
    eq(w.path, nil, "no path to type")
    eq(w.use_file, nil)
    state.answer = path .. "\n"
    w.choose:_click()
    has(state.commands[#state.commands], "--filename='" .. env.dir_video .. "/'")
    eq(w.target.text, "File mine.srt")
    w.thank:_click()
    local md5 = H.real_popen('md5sum "' .. path .. '"'):read("*l"):match("^%x+")
    eq(last(env, "PUT " .. API .. "/subtitles/thanks").body.subtitle, { md5 = md5 })
  end)

  it("cancelled: nothing changes", function()
    local state = { commands = {}, answer = "" }
    local env = launch({ popen = picker(state, "kdialog") })
    local w = rate_window(env)
    local before = w.target.text
    w.choose:_click()
    has(state.commands[#state.commands], "kdialog ")
    eq(w.target.text, before)
    eq(env.message(), "")
  end)

  it("macOS: osascript's choose file, the folder passed as an argument (quotes kept whole)", function()
    local state = { commands = {}, answer = "" }
    local env = launch({ popen = picker(state), macos = true })
    local w = rate_window(env)
    local folder = H.tmpdir() .. "/it's here"
    H.real_execute('mkdir -p "' .. folder .. '"')
    H.write_file(folder .. "/old.srt", "1\n00:00:01,000 --> 00:00:02,000\nOld\n")
    state.answer = folder .. "/old.srt\n"
    w.choose:_click()
    eq(w.target.text, "File old.srt<br>&nbsp;", "macOS: kept two lines")
    state.answer = ""
    w.choose:_click() -- starts where the last file was
    local cmd = state.commands[#state.commands]
    has(cmd, "osascript ")
    has(cmd, "choose file with prompt (item 1 of argv) default location ((POSIX file (item 2 of argv)) as alias)")
    has(cmd, "'return POSIX path of chosen' -e 'end run' 'Choose a subtitle file' '"
      .. folder:gsub("'", "'\\''") .. "/'")
  end)

  it("no picker: no button; Use this file as before", function()
    local env = launch()
    local w = rate_window(env)
    eq(w.choose, nil)
    ok(w.path and w.use_file, "path field and Use this file")
  end)
end)
