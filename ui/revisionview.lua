local core = require "core"
local Doc = require "core.doc"
local DocView = require "core.docview"
local common = require "core.common"
local syntax = require "core.syntax"
local command = require "core.command"

---Editable revision content with no checkout filename until Save As.
---@class plugins.scm.ui.RevisionView : core.docview
---@field path string
---@field revision string
---@field project_dir string
local RevisionView = DocView:extend()

---@class plugins.scm.ui.RevisionDoc : core.doc
---@field view? plugins.scm.ui.RevisionView
local RevisionDoc = Doc:extend()

function RevisionDoc:new(path, content)
  RevisionDoc.super.new(self)
  self.suggested_extension = path:match("%.([^./\\]+)$")
  self.crlf = content:find("\r\n", 1, true) ~= nil
  self:insert(1, 1, (content:gsub("\r\n", "\n")))
  self:clear_undo_redo()
  self.syntax = syntax.get(path, self.lines[1])
  self.highlighter:soft_reset()
end

function RevisionDoc:set_filename(filename, abs_filename)
  RevisionDoc.super.set_filename(self, filename, abs_filename)
  if self.view then self.view.project_dir = nil end
end

---@param path string
---@param revision string
---@param content string
---@param project_dir string
function RevisionView:new(path, revision, content, project_dir)
  local doc = RevisionDoc(path, content)
  RevisionView.super.new(self, doc)
  doc.view = self
  core.docs[#core.docs + 1] = doc
  self.path, self.revision, self.project_dir = path, revision, project_dir
end

function RevisionView:get_name()
  if self.doc.filename then return RevisionView.super.get_name(self) end
  local revision = self.revision:sub(1, 12)
  if self.revision:sub(-1) == "^" then revision = revision .. "^" end
  return common.basename(self.path) .. " [" .. revision
    .. "]" .. (self.doc:is_dirty() and "*" or "")
end

function RevisionView:get_state()
  if self.doc.filename then return RevisionView.super.get_state(self) end
end

function RevisionView:try_close(close)
  if self.doc.filename or not self.doc:is_dirty()
    or #core.get_views_referencing_doc(self.doc) > 1
  then
    return RevisionView.super.try_close(self, close)
  end
  core.nag_view:show("Unsaved Revision",
    "Save this edited revision to a file before closing?", {
      { text = "Save As...", default_yes = true },
      { text = "Discard" },
      { text = "Cancel", default_no = true },
    }, function(item)
      if item.text == "Discard" then close()
      elseif item.text == "Save As..." then
        core.set_active_view(self)
        command.perform("doc:save-as")
      end
    end)
end

return RevisionView
