--
-- HistoryResults Widget/View.
-- @copyright Jefferson Gonzalez
-- @license MIT
--
local core = require "core"
local common = require "core.common"
local command = require "core.command"
local style = require "core.style"
local Widget = require "widget"
local Label = require "widget.label"
local Line = require "widget.line"
local ListBox = require "widget.listbox"
local TextBox = require "widget.textbox"
local SelectBox = require "widget.selectbox"
local ContextMenu = require "core.contextmenu"

---@type plugins.scm
local scm

---@class plugins.scm.ui.HistoryResults : widget
---@field public searching boolean
---@field public symbol string
---@field private title widget.label
---@field private line widget.line
---@field private list_container widget
---@field private list widget.listbox
---@field private filter_mode widget.selectbox
---@field private target string?
---@field private target_type "branch"|"tag"?
---@field private range_base string?
---@field private current_commit string?
---@field private backend plugins.scm.backend?
---@overload fun(project_dir:string,path?:string,target?:string,target_type?:"branch"|"tag",backend?:plugins.scm.backend,range_base?:string):plugins.scm.ui.HistoryResults
local HistoryResults = Widget:extend()

---@type core.contextmenu
HistoryResults.menu = ContextMenu()
require "plugins.scm.ui.listmenu" (HistoryResults.menu)

---Constructor
---@param project_dir string
---@param path? string
---@param target? string
---@param target_type? "branch"|"tag"
---@param backend? plugins.scm.backend
---@param range_base? string
function HistoryResults:new(project_dir, path, target, target_type, backend, range_base)
  HistoryResults.super.new(self)

  if not scm then
    scm = require "plugins.scm"
    ---@cast scm plugins.scm
  end

  self.defer_draw = false
  self.project_dir = project_dir
  self.is_file = false
  self.target = target
  self.target_type = target_type or (target and "branch" or nil)
  self.range_base = range_base
  self.current_commit = nil
  self.backend = backend

  self.searching = true
  if path then
    self.path = common.relative_path(project_dir, path)
    self.abs_path = path
    self.is_file = true
  else
    self.path = common.basename(project_dir)
  end

  local title_path = target and self.is_file
    and (self.path .. " on " .. target)
    or (target or self.path)
  if self.range_base and target then
    title_path = target .. " not on " .. self.range_base
    if self.is_file then
      title_path = self.path .. " on " .. title_path
    end
  end
  self.name = title_path .. " - Commits History"
  self.title = Label(self, "History for: " .. title_path)
  self.line = Line(self, 2, style.padding.x)
  self.textbox = TextBox(self, "", "filter commits...", { clearable = true })
  self.filter_mode = SelectBox(self, "Filter By")
  self.filter_mode:add_option("All Fields", "all")
  self.filter_mode:add_option("Author", "author")
  self.filter_mode:add_option("Commit ID", "id")
  self.filter_mode:add_option("Description", "description")
  self.filter_mode:set_selected(1)

  self.list_container = Widget(self)
  self.list_container.border.width = 0
  self.list_container:set_size(200, 200)

  self.list = ListBox(self.list_container)
  self.list.border.width = 0

  self.list:enable_expand(true)
  self.list:add_column("Commit")
  self.list:add_column("Author")
  self.list:add_column("Date")
  self.list:add_column("Summary")

  local list_on_mouse_pressed = self.list.on_mouse_pressed
  self.list.on_mouse_pressed = function(this, button, x, y, clicks)
    ---@cast this widget.listbox
    list_on_mouse_pressed(this, button, x, y, clicks)
    if button == "left" and clicks > 1 then
      local idx = this:get_selected()
      if idx then
        self:on_selected(idx, this:get_row_data(idx))
      end
    end
  end

  self.textbox.on_change = function(this, value)
    if not self.searching then self:filter_commits(value) end
  end
  self.filter_mode.on_change = function()
    if not self.searching then self:filter_commits(self.textbox:get_text()) end
  end

  self.border.width = 0
  self:set_size(200, 200)
  self:show()

  if backend then
    backend:get_current_commit(project_dir, function(commit)
      self.current_commit = commit
    end)
  end
end

---@return plugins.scm.backend.commit? commit_data
function HistoryResults:get_selected_data()
  local idx = self.list:get_selected()
  if idx then
    return self.list:get_row_data(idx)
  end
  return nil
end

---@return boolean
function HistoryResults:selected_is_current_commit()
  local data = self:get_selected_data()
  if not data or not data.hash or not self.current_commit then
    return false
  end
  return data.hash == self.current_commit
    or data.hash:find(self.current_commit, 1, true) == 1
    or self.current_commit:find(data.hash, 1, true) == 1
end

function HistoryResults:on_mouse_pressed(button, x, y, clicks)
  local processed = HistoryResults.super.on_mouse_pressed(self, button, x, y, clicks)
  local handled = false
  if button == "right" and self.list:mouse_on_top(x, y) then
    handled = HistoryResults.menu:on_mouse_pressed(button, x, y, clicks)
  end
  return handled or processed
end

---Add a new commit element to the history.
---@param commit plugins.scm.backend.commit
function HistoryResults:add_commit(commit)
  local row = {
    style.syntax.string, commit.hash:sub(1, 8),
    ListBox.COLEND,
    style.syntax.keyword, commit.author,
    ListBox.COLEND,
    style.syntax.literal, commit.date,
    ListBox.COLEND,
    style.text, commit.summary
  }

  self.list:add_row(row, commit)
  core.redraw = true
end

function HistoryResults:clear_commits()
  self.searching = true
  self.list:filter(nil)
  self.list:clear()
  self.list.rows_original = {}
  self.list.row_data_original = {}
  self.list.rows_idx_original = {}
  self.list:resize_to_parent()
end

---@param history plugins.scm.backend.commit[]
---@param backend plugins.scm.backend
function HistoryResults:populate(history, backend)
  for idx, commit in ipairs(history) do
    self:add_commit(commit)
    if idx % 100 == 0 then
      core.redraw = true
      self.list:resize_to_parent()
      backend:yield()
    end
  end
  core.redraw = true
  self.list:resize_to_parent()
  self:stop_searching()
end

function HistoryResults:refresh()
  if self.backend then
    self:clear_commits()
    self.current_commit = nil
    self.backend:get_current_commit(self.project_dir, function(commit)
      self.current_commit = commit
    end)
    local callback = function(history)
      if history and type(history) == "table" and #history > 0 then
        self:populate(history, self.backend)
      else
        self:stop_searching()
        core.warn("SCM: no commit history for '%s'.", self.path)
      end
    end
    if self.range_base and self.target then
      self.backend:get_commit_range_history(
        self.is_file and self.abs_path or nil,
        self.project_dir,
        callback,
        self.target,
        self.range_base,
        self.target_type
      )
    else
      self.backend:get_commit_history(
        self.is_file and self.abs_path or nil,
        self.project_dir,
        callback,
        self.target,
        self.target_type
      )
    end
  else
    core.warn("SCM: current project directory is not versioned.")
  end
end

function HistoryResults:stop_searching()
  self.searching = false
  self:filter_commits(self.textbox:get_text())
end

---Keep the backend's history order rather than ranking matching commits.
---@param value string
function HistoryResults:filter_commits(value)
  local mode = self.filter_mode:get_selected_data()
  if value == "" then
    self.list:filter(nil)
  else
    self.list:filter(function(_, index, _, commit)
      local text
      if mode == "author" then text = commit.author or ""
      elseif mode == "id" then text = commit.hash or ""
      elseif mode == "description" then
        text = (commit.summary or "") .. "\n" .. (commit.message or "")
      else
        text = table.concat({ commit.hash or "", commit.author or "",
          commit.date or "", commit.summary or "", commit.message or "" }, " ")
      end
      if system.fuzzy_match(text, value, false) then
        return -index
      end
    end)
  end
  core.redraw = true
end

---@param idx integer
---@param data plugins.scm.backend.commit
function HistoryResults:on_selected(idx, data)
  scm.open_commit_diff(data.hash, self.project_dir)
end

function HistoryResults:update()
  if not HistoryResults.super.update(self) then return end
  -- update the positions and sizes
  self.background_color = style.background
  self.title:set_position(style.padding.x, style.padding.y)
  if not self.searching or #self.list.rows > 0 then
    local label = "Commits: "
    if self.searching then
      label = "Loading Commits: "
    end
    local target = "Path: \"" .. self.path .. "\""
    if self.target then
      local name = self.target_type == "tag" and "Tag" or "Branch"
      target = name .. ": \"" .. self.target .. "\""
      if self.range_base then
        target = target .. ", Not On: \"" .. self.range_base .. "\""
      end
      if self.is_file then
        target = target .. ", Path: \"" .. self.path .. "\""
      end
    end
    self.title:set_label(
      label
        .. #self.list.rows
        .. ", "
        .. target
    )
  end
  self.line:set_position(0, self.title:get_bottom() + 10)
  local pad = style.padding.x
  local available = math.max(0, self:get_width() - pad * 2)
  local gap = math.min(pad, available)
  local mode_width = math.min(available * 0.45,
    self.filter_mode:get_font():get_width("Description")
      + pad * 3 + style.icon_font:get_width("+"))
  self.textbox:set_position(pad, self.line:get_bottom() + 5)
  self.textbox:set_size(math.max(0, available - gap - mode_width))
  self.filter_mode:set_position(self.textbox:get_right() + gap,
    self.textbox.position.ry)
  self.filter_mode:set_size(mode_width, self.textbox:get_height())
  local top = math.max(self.textbox:get_bottom(),
    self.filter_mode:get_bottom()) + 10
  self.list_container:set_position(pad, top)
  self.list_container:set_size(
    available,
    math.max(0, self.size.y - top - style.padding.y)
  )
end


-- register history commands
command.add(
  function()
    return core.active_view:is(HistoryResults)
      and not core.active_view.searching,
      core.active_view
  end, {
  ["scm-history:copy-commit-hash"] = function(hr)
    ---@cast hr plugins.scm.ui.HistoryResults
    local data = hr:get_selected_data()
    if data then
      system.set_clipboard(data.hash)
      core.log("Copied hash: %s", data.hash or "nothing")
    end
  end,

  ["scm-history:view-diff"] = function(hr)
    ---@cast hr plugins.scm.ui.HistoryResults
    local data = hr:get_selected_data()
    if data then
      scm.open_commit_diff(data.hash, hr.project_dir)
    end
  end,

  ["scm-history:refresh"] = function(hr)
    ---@cast hr plugins.scm.ui.HistoryResults
    hr:refresh()
  end
})

command.add(
  function()
    return core.active_view:is(HistoryResults)
      and not core.active_view.searching
      and core.active_view.backend
      and core.active_view.backend:supports_cherry_pick()
      and core.active_view.current_commit
      and core.active_view:get_selected_data()
      and not core.active_view:selected_is_current_commit(),
      core.active_view
  end, {
  ["scm-history:cherry-pick"] = function(hr)
    ---@cast hr plugins.scm.ui.HistoryResults
    local data = hr:get_selected_data()
    if data then
      scm.cherry_pick(data.hash, hr.project_dir)
    end
  end
})

command.add(
  function()
    return core.active_view:is(HistoryResults)
      and not core.active_view.searching
      and core.active_view:selected_is_current_commit(),
      core.active_view
  end, {
  ["scm-history:amend-current-commit"] = function(hr)
    ---@cast hr plugins.scm.ui.HistoryResults
    local data = hr:get_selected_data()
    if data then
      scm.open_amend_commit_message(hr.project_dir, data.hash)
    end
  end
})

local function selected_file_history()
  local view = core.active_view
  if not view:is(HistoryResults) or view.searching or not view.is_file
    or not view:get_selected_data()
  then
    return false
  end
  local info = system.get_file_info(view.abs_path)
  return not info or info.type == "file", view
end

local function file_options(view, commit)
  return { owner = view, is_current = function()
    return not view.searching and view:get_selected_data() == commit
  end }
end

command.add(selected_file_history, {
  ["scm-history:open-file"] = function(hr)
    local data = hr:get_selected_data()
    scm.open_revision_file(data.hash, hr.abs_path, hr.project_dir,
      file_options(hr, data))
  end,

  ["scm-history:compare-with-head"] = function(hr)
    local data = hr:get_selected_data()
    scm.compare_revision_with_head(data.hash, hr.abs_path, hr.project_dir,
      file_options(hr, data))
  end,

  ["scm-history:compare-with-current"] = function(hr)
    ---@cast hr plugins.scm.ui.HistoryResults
    local data = hr:get_selected_data()
    if data then
      scm.open_commit_file(data.hash, hr.abs_path)
    end
  end
})


--- register context menu entries
HistoryResults.menu:register(
  function()
    return core.active_view:is(HistoryResults)
      and not core.active_view.searching
  end, {
    { text = "View Diff", command = "scm-history:view-diff" },
    { text = "Amend Current Commit", command = "scm-history:amend-current-commit" },
    { text = "Copy Commit Hash", command = "scm-history:copy-commit-hash" },
    ContextMenu.DIVIDER,
    { text = "Refresh", command = "scm-history:refresh" }
})

HistoryResults.menu:register(
  function()
    return core.active_view:is(HistoryResults)
      and not core.active_view.searching
      and core.active_view.backend
      and core.active_view.backend:supports_cherry_pick()
      and core.active_view.current_commit
      and core.active_view:get_selected_data()
      and not core.active_view:selected_is_current_commit()
  end, {
    { text = "Cherry Pick Commit", command = "scm-history:cherry-pick" }
})

HistoryResults.menu:register(
  selected_file_history, {
    ContextMenu.DIVIDER,
    { text = "Open File", command = "scm-history:open-file" },
    { text = "Compare With HEAD", command = "scm-history:compare-with-head" },
    { text = "Compare With Current", command = "scm-history:compare-with-current" }
})


return HistoryResults
