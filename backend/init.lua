local core = require "core"
local util = require "plugins.scm.util"
local DirWatch = require "core.dirwatch"
local Object = require "core.object"

---@alias plugins.scm.backend.filestatus
---| "added"
---| "edited"
---| "deleted"
---| "renamed"
---| "unchanged"
---| "untracked"

---@class plugins.scm.backend.filechange
---@field status plugins.scm.backend.filestatus
---@field staged boolean
---@field unstaged? boolean
---@field conflicted? boolean
---@field untracked_directory? boolean One entry represents the entire subtree.
---@field path string
---@field new_path string?

---@class plugins.scm.backend.stats
---@field inserts integer
---@field deletes integer
---@field modified integer

---@class plugins.scm.backend.branch
---@field name string
---@field remote? string
---@field remote_only? boolean
---@field date? string
---@field commit string
---@field message? string

---@class plugins.scm.backend.tag
---@field name string
---@field date? string
---@field commit string
---@field message? string
---@field annotated? boolean

---@class plugins.scm.backend.cache
---@field name string
---@field path string
---@field expires number
---@field value any

---Representation of a commit data.
---@class plugins.scm.backend.commit
---@field hash string
---@field author string
---@field date string
---@field summary string Commit subject
---@field message? string Commit body, excluding the subject

---@class plugins.scm.backend.blame
---@field commit string
---@field author string
---@field date string

---@alias plugins.scm.backend.onexecute fun(proc?:process, errmsg?:string, errcode?:number)
---@alias plugins.scm.backend.ongetdiff fun(diff?:string, cached?:boolean, errmsg?:string)
---@alias plugins.scm.backend.ongetfile fun(content?:string, errmsg?:string, revision?:string)
---@alias plugins.scm.backend.ongetbranch fun(branch?:string, cached?:boolean)
---@alias plugins.scm.backend.ongetbranches fun(branches?:plugins.scm.backend.branch[], cached?:boolean)
---@alias plugins.scm.backend.ongettags fun(tags?:plugins.scm.backend.tag[], cached?:boolean)
---@alias plugins.scm.backend.ongetchanges fun(changes?:plugins.scm.backend.filechange[], cached?:boolean)
---@alias plugins.scm.backend.ongetcommithistory fun(changes?:plugins.scm.backend.commit[], cached?:boolean)
---@alias plugins.scm.backend.ongetcommit fun(commit?:plugins.scm.backend.commit, cached?:boolean, errmsg?:string)
---@alias plugins.scm.backend.ongetfilestatus fun(status?:plugins.scm.backend.filestatus, cached?:boolean)
---@alias plugins.scm.backend.ongetfileblame fun(list?:plugins.scm.backend.blame[], cached?:boolean)
---@alias plugins.scm.backend.ongetstaged fun(files?:table<string,boolean>, cached?:boolean)
---@alias plugins.scm.backend.ongetstats fun(stats?:plugins.scm.backend.stats, cached?:boolean)
---@alias plugins.scm.backend.ongetstatus fun(status?:string, cached?:boolean)
---@alias plugins.scm.backend.onnewcommit plugins.scm.backend.onexecstatus
---@alias plugins.scm.backend.onexecstatus fun(success:boolean, errmsg?:string, requires_credentials?:boolean, requires_pull_strategy?:boolean)
---@alias plugins.scm.backend.rebasestrategy "normal"|"ours"|"theirs"
---@alias plugins.scm.backend.onrebasestatus fun(success:boolean, errmsg?:string, requires_rebase_resolution?:boolean)
---@alias plugins.scm.backend.oncherrypickstatus fun(success:boolean, errmsg?:string, requires_resolution?:boolean)

---Base functionality to implement a SCM backend with async support.
---@class plugins.scm.backend : core.object
---@field name string
---@field blocking boolean
---@field command string
---@field cache plugins.scm.backend.cache[]
---@field process_threads table<table,boolean>
---@field super plugins.scm.backend
local Backend = Object:extend()

---Constructor
---@param name string
---@param command string
function Backend:new(name, command)
  self.name = name
  self.cache = {}
  self.next_clean = os.time() + 20
  self.blocking = false
  self.process_threads = {}
  self.watch = DirWatch()
  self:set_command(command)
end

---Set the path to the scm executable.
---@param command string
---@return boolean found
function Backend:set_command(command)
  if util.command_exists(command) then
    self.command = command
    return true
  end
  self.command = nil
  return false
end

---Execute coroutine.yield if blocking mode is disabled.
---@param wait? number
function Backend:yield(wait)
  if not self.blocking then
    local co, is_main = coroutine.running()
    -- only yield if we are inside a coroutine
    if co and not is_main then
      coroutine.yield(wait)
    end
  end
end

---Enable or disable coroutine execution of process calls.
---@param enabled boolean
function Backend:set_blocking_mode(enabled)
  self.blocking = enabled
end

---Add a value into a temporary cache, this is useful to cache the ouput
---of commands for faster retrieveal until the given expire period.
---@param name string
---@param value any
---@param path string
---@param expires? integer Amount of seconds to expire, defaults to 5
function Backend:add_to_cache(name, value, path, expires)
  local found = nil
  for i, cache in ipairs(self.cache) do
    if cache.name == name and cache.path == path then
      found = i
      break
    end
  end

  if found then
    self.cache[found].value = value
    self.cache[found].expires = os.time() + (expires or 5)
  else
    table.insert(self.cache, {
      name = name,
      value = value,
      path = path,
      expires = os.time() + (expires or 5)
    })
  end
end

---Removes all expired cached elements.
function Backend:clean_cache()
  local current_time = os.time()

  if self.next_clean > current_time then return end

  local deleted = 0
  for i=1, #self.cache do
    local cache = self.cache[i-deleted]
    if cache.expires < current_time then
      table.remove(self.cache, i-deleted)
      deleted = deleted + 1
    end
  end

  self.next_clean = current_time + 20
end

---Mark a cached value as expired to force new retrieval.
---@param name string
---@param path? string
function Backend:expire_cache(name, path)
  for _, value in ipairs(self.cache) do
    if not path then
      if value.name == name then
        value.expires = 0
      end
    elseif value.name == name and value.path == path then
      value.expires = 0
      break
    end
  end
end

---Get a value that was previously stored on the cache.
---@param name string
---@param path string
function Backend:get_from_cache(name, path)
  self:clean_cache()

  local found = nil
  for i, cache in ipairs(self.cache) do
    if cache.name == name and cache.path == path then
      found = i
      break
    end
  end

  if found then
    if self.cache[found].expires >= os.time() then
      return self.cache[found].value
    end
    table.remove(self.cache, found)
  end

  return nil
end

---Iterates over all the lines that the running process is outputting.
---The iterator can return an empty line while the process gets ready to output.
---@param proc process
---@param from? string | "stdout" | "stderr"
---@return fun():integer,string
function Backend:get_process_lines(proc, from)
  local output = self:get_process_output(proc, from)
  return coroutine.wrap(function()
    local line_num = 1
    for line in (output.."\n"):gmatch("(.-)".."\n") do
      coroutine.yield(line_num, line)
      line_num = line_num + 1
    end
  end)
end

local PROCESS_OUTPUT = setmetatable({}, { __mode = "k" })

-- Process userdata may outlive many refreshes before Lua collects it.
local function close_streams(proc)
  if not proc.close_stream then return end
  proc:close_stream(process.STREAM_STDIN)
  proc:close_stream(process.STREAM_STDOUT)
  proc:close_stream(process.STREAM_STDERR)
end

---Gets all the output of the process at once, this function yields
---while reading to allow async support when ran from a coroutine.
---@param proc process
---@param from? string | "stdout" | "stderr"
---@return string
function Backend:get_process_output(proc, from)
  if not proc then
    return ""
  end
  from = from or "stdout"
  local cached = PROCESS_OUTPUT[proc]
  if cached then
    local output = cached[from] or ""
    cached[from] = ""
    return output
  end
  local chunks = { stdout = {}, stderr = {} }
  local read_size = 1024 * 10
  local iterations = 0
  while true do
    -- Observe exit before reading so the final buffered bytes are drained.
    local running = proc:running()
    local received = false
    -- Drain both pipes: a full stderr pipe can otherwise block stdout/exit.
    for _, stream in ipairs({ "stdout", "stderr" }) do
      local reader = proc["read_" .. stream]
      local read = reader and reader(proc, read_size)
      if read ~= nil and read ~= "" then
        chunks[stream][#chunks[stream] + 1] = read
        received = true
      end
    end
    if not running and not received then
      break
    end
    iterations = iterations + 1
    if iterations % 10 == 0 then
      self:yield()
    end
  end
  close_streams(proc)
  cached = {
    stdout = table.concat(chunks.stdout),
    stderr = table.concat(chunks.stderr),
  }
  PROCESS_OUTPUT[proc] = cached
  local output = cached[from] or ""
  cached[from] = ""
  return output
end

---Call the scm command with the given parameters.
---@param callback plugins.scm.backend.onexecute
---@param directory string Path of project directory
---@param ... string parameters to pass to associated command
---@return boolean started
function Backend:execute(callback, directory, ...)
  return self:execute_with_options(
    callback, self:get_process_options(directory), ...
  )
end

local function finish_process(callback, proc, errmsg, errcode)
  core.try(callback, proc, errmsg, errcode)
  if not proc then return end
  if proc:running() then proc:kill() end
  -- Also release pipes when the callback failed or skipped reading output.
  if not PROCESS_OUTPUT[proc] then close_streams(proc) end
end

---@param self plugins.scm.backend
---@param callback plugins.scm.backend.onexecute
---@param proc? process
---@param errmsg? string
---@param errcode? number
local function add_process_thread(self, callback, proc, errmsg, errcode)
  -- UI jobs can retain recycled numeric IDs; keep command ownership separate.
  local key = {}
  self.process_threads[key] = true
  core.add_thread(function()
    finish_process(callback, proc, errmsg, errcode)
    self.process_threads[key] = nil
  end, key)
end

---Execute with per-command options without changing shared backend state.
---@param callback plugins.scm.backend.onexecute
---@param options process.options
---@param ... string
---@return boolean started
function Backend:execute_with_options(callback, options, ...)
  if not self.command then
    local errmsg = self.name .. " executable is unavailable."
    if self.blocking then
      callback(nil, errmsg, -1)
    else
      add_process_thread(self, callback, nil, errmsg, -1)
    end
    return false
  end
  local command = table.pack(self.command, ...)
  local ran, proc, errmsg, errcode = pcall(process.start, command, options)
  if not ran then
    proc, errmsg, errcode = nil, tostring(proc), -1
  end
  if self.blocking then
    finish_process(callback, proc, errmsg, errcode)
  else
    add_process_thread(self, callback, proc, errmsg, errcode)
  end
  if not proc then
    core.error(
      "[SCM] could not start '%s' in '%s' - %s:%s",
      table.concat(command, " "), options.cwd or ".", errmsg, errcode
    )
  end
  return proc ~= nil
end

---Write a commit message to a temporary file and run a callback with its path.
---@param message string Commit message
---@param callback fun(filename?:string, cleanup?:fun(), errmsg?:string)
function Backend:with_commit_message_file(message, callback)
  local temp_dir = os.getenv("TMPDIR") or os.getenv("TEMP") or os.getenv("TMP")
    or (PLATFORM == "Windows" and nil or "/tmp")
  local filename = temp_dir
    and core.temp_filename(".scm-commit-message", temp_dir)
    or core.temp_filename(".scm-commit-message")
  local file, errmsg = io.open(filename, "wb")
  if not file and temp_dir then
    filename = core.temp_filename(".scm-commit-message")
    file, errmsg = io.open(filename, "wb")
  end
  if not file then
    callback(nil, nil, errmsg)
    return
  end
  file:write(message)
  file:close()
  callback(filename, function()
    os.remove(filename)
  end)
end

---Build process options for SCM command execution.
---@param directory string Path of project directory
---@return process.options
function Backend:get_process_options(directory)
  return {cwd = directory}
end

---Check if given directory is source controlled by current backend.
---@param directory string Project directory
---@return boolean detected
---@diagnostic disable-next-line
function Backend:detect(directory) return false end

---Custom project watching to perform neccesary updates.
---@param directory string Project directory
---@diagnostic disable-next-line
function Backend:watch_project(directory) end

---Unregister project watching.
---@param directory string Project directory
---@diagnostic disable-next-line
function Backend:unwatch_project(directory) end

---Report if the backend has a staging area.
---@return boolean
function Backend:has_staging() return false end

---Add a file path to staging area.
---@param file string Absolute path to file
---@param directory string Project directory
---@param callback plugins.scm.backend.onexecstatus
---@diagnostic disable-next-line
function Backend:stage_file(file, directory, callback) callback(false, "not implemented") end

---Remove a file path from staging area.
---@param file string Absolute path to file
---@param directory string Project directory
---@param callback plugins.scm.backend.onexecstatus
---@diagnostic disable-next-line
function Backend:unstage_file(file, directory, callback) callback(false, "not implemented") end

---Retrieve the list of all staged files.
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetstaged
---@diagnostic disable-next-line
function Backend:get_staged(directory, callback) callback(nil) end

---Report if there are changes that can be committed.
---@param directory string Project directory
---@param callback fun(has_changes:boolean)
function Backend:has_commit_changes(directory, callback)
  self:get_changes(directory, function(changes)
    for _, change in ipairs(changes or {}) do
      if change.status ~= "untracked" then
        callback(true)
        return
      end
    end
    callback(false)
  end)
end

---Retrieve the current branch.
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetbranch
---@diagnostic disable-next-line
function Backend:get_branch(directory, callback) callback(nil) end

---Retrieve all branches with the latest commit of each branch.
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetbranches
---@diagnostic disable-next-line
function Backend:get_branches(directory, callback) callback(nil) end

---Retrieve all tags with the commit each tag points to.
---@param directory string Project directory
---@param callback plugins.scm.backend.ongettags
---@diagnostic disable-next-line
function Backend:get_tags(directory, callback) callback(nil) end

---Create a new branch from the given base branch.
---@param branch string Branch to create
---@param base_branch string Branch or revision to base the new branch from
---@param directory string Project directory
---@param callback plugins.scm.backend.onexecstatus
---@diagnostic disable-next-line
function Backend:create_branch(branch, base_branch, directory, callback) callback(false, "not implemented") end

---Rebase a branch onto another branch or revision.
---@param branch string Branch to rebase
---@param base_branch string Branch or revision to rebase onto
---@param directory string Project directory
---@param callback plugins.scm.backend.onrebasestatus
---@param strategy? plugins.scm.backend.rebasestrategy Conflict strategy when supported
---@diagnostic disable-next-line
function Backend:rebase_branch(branch, base_branch, directory, callback, strategy) callback(false, "not implemented") end

---Report if rebasing branches is supported.
---@return boolean
function Backend:supports_rebase_branch() return false end

---Create a new tag from the given target revision.
---@param tag string Tag to create
---@param target string Branch, tag, commit or revision to tag
---@param directory string Project directory
---@param callback plugins.scm.backend.onexecstatus
---@param annotated? boolean Create an annotated tag when supported
---@param message? string Message for annotated tags when supported
---@diagnostic disable-next-line
function Backend:create_tag(tag, target, directory, callback, annotated, message) callback(false, "not implemented") end

---Update an existing tag by replacing the target and supported metadata.
---@param tag string Tag to update
---@param old_commit string Commit currently associated with the tag
---@param target string Branch, tag, commit or revision to tag
---@param directory string Project directory
---@param callback plugins.scm.backend.onexecstatus
---@param annotated? boolean Create an annotated tag when supported
---@param message? string Message for annotated tags when supported
---@diagnostic disable-next-line
function Backend:update_tag(tag, old_commit, target, directory, callback, annotated, message) callback(false, "not implemented") end

---Checkout the given branch, commit, tag or other backend-supported revision.
---@param target string Branch, commit or revision to checkout
---@param directory string Project directory
---@param callback plugins.scm.backend.onexecstatus
---@diagnostic disable-next-line
function Backend:checkout(target, directory, callback) callback(false, "not implemented") end

---Cherry-pick the given commit into the current checkout.
---@param commit string Commit hash or backend-supported revision
---@param directory string Project directory
---@param callback plugins.scm.backend.oncherrypickstatus
---@diagnostic disable-next-line
function Backend:cherry_pick(commit, directory, callback) callback(false, "not implemented", false) end

---Report if cherry-picking commits is supported.
---@return boolean
function Backend:supports_cherry_pick() return false end

---Delete the given branch.
---@param branch string Branch to delete
---@param directory string Project directory
---@param callback plugins.scm.backend.onexecstatus
---@param force? boolean Force deletion when supported by the backend
---@diagnostic disable-next-line
function Backend:delete_branch(branch, directory, callback, force) callback(false, "not implemented") end

---Delete the given tag.
---@param tag string Tag to delete
---@param commit string Commit associated with the tag
---@param directory string Project directory
---@param callback plugins.scm.backend.onexecstatus
---@diagnostic disable-next-line
function Backend:delete_tag(tag, commit, directory, callback) callback(false, "not implemented") end

---Retrieve a list of file changes.
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetchanges
---@diagnostic disable-next-line
function Backend:get_changes(directory, callback) callback({}, false) end

---Retrieve a review snapshot; staged and unstaged can both be true.
---@param directory string
---@param callback fun(changes:table[]?, errmsg?:string)
function Backend:get_working_changes(directory, callback)
  self:get_changes(directory, function(list)
    if not list then
      callback(nil, "Could not retrieve repository changes.")
      return
    end
    local result = {}
    for _, entry in ipairs(list) do
      local copy = {}
      for k, v in pairs(entry) do
        copy[k] = v
      end
      copy.unstaged = not copy.staged
      result[#result + 1] = copy
    end
    callback(result)
  end)
end

---Stage or unstage a review entry, including both paths of a rename.
---@param entry plugins.scm.backend.filechange
---@param directory string
---@param reverse boolean
---@param callback plugins.scm.backend.onexecstatus
function Backend:stage_change(entry, directory, reverse, callback)
  local fn = reverse and self.unstage_file or self.stage_file
  fn(self, entry.new_path or entry.path, directory, callback)
end

---Retrieve the index diff for a file, separate from its working tree diff.
---@param file string
---@param directory string
---@param callback fun(diff?:string, errmsg?:string)
function Backend:get_staged_file_diff(file, directory, callback)
  callback(nil, "This backend does not have an index diff.")
end

---@return boolean
function Backend:supports_partial_staging()
  return false
end

---Retrieve an interrupted operation, if the backend has one.
---@param directory string
---@param callback fun(operation:table?, errmsg?:string)
function Backend:get_operation_status(directory, callback)
  callback(nil)
end

---Continue or abort an interrupted operation.
---@param directory string
---@param operation string
---@param action "continue"|"abort"|"skip"
---@param callback plugins.scm.backend.onexecstatus
function Backend:resolve_operation(directory, operation, action, callback)
  callback(false, "Operation control is not supported by this backend.")
end

---@return boolean
function Backend:supports_stashes()
  return false
end

---@param directory string
---@param callback fun(stashes:table[]?, errmsg?:string)
function Backend:get_stashes(directory, callback)
  callback(nil, "Stashes are not supported.")
end

---@param directory string
---@param message string
---@param callback plugins.scm.backend.onexecstatus
function Backend:save_stash(directory, message, callback)
  callback(false, "Stashes are not supported.")
end

---@param id string
---@param directory string
---@param callback plugins.scm.backend.onexecstatus
function Backend:apply_stash(id, directory, callback)
  callback(false, "Stashes are not supported.")
end

---@param id string
---@param directory string
---@param callback plugins.scm.backend.onexecstatus
function Backend:delete_stash(id, directory, callback)
  callback(false, "Stashes are not supported.")
end

---@param id string
---@param directory string
---@param callback fun(diff?:string, errmsg?:string)
function Backend:get_stash_diff(id, directory, callback)
  callback(nil, "Stashes are not supported.")
end

---Apply or reverse a reviewed patch to the index only.
---@param patch string
---@param directory string
---@param reverse boolean
---@param callback plugins.scm.backend.onexecstatus
function Backend:apply_index_patch(patch, directory, reverse, callback)
  callback(false, "Partial staging is not supported by this backend.")
end

---Retrieve a bounded page of history for the repository workbench.
---@param directory string
---@param callback fun(history:table[]?, errmsg?:string)
---@param target? string
---@param limit? integer
---@param target_type? "branch"|"tag"
function Backend:get_review_history(
  directory,
  callback,
  target,
  limit,
  target_type
)
  self:get_commit_history(nil, directory, function(history)
    if not history then
      callback(nil, "Could not retrieve history.")
      return
    end
    local result = {}
    for i = 1, math.min(#history, limit or 200) do
      result[i] = history[i]
    end
    callback(result)
  end, target, target_type or "branch")
end

---Retrieve the commit history.
---@param path? string If not nil get commit history of specific file or directory.
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetcommithistory
---@param target? string If not nil get commit history for a specific branch or tag.
---@param target_type? "branch"|"tag"
---@diagnostic disable-next-line
function Backend:get_commit_history(path, directory, callback, target, target_type) callback(nil) end

---Retrieve commit history reachable from target but not from base.
---@param path? string If not nil get commit history of specific file or directory.
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetcommithistory
---@param target string Branch, tag, commit or revision to include.
---@param base? string Branch, tag, commit or revision to exclude.
---@param target_type? "branch"|"tag"
---@diagnostic disable-next-line
function Backend:get_commit_range_history(path, directory, callback, target, base, target_type) callback(nil) end

---Retrieve the entire project unified diff.
---@param id string Hash of the commit
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetcommit
---@diagnostic disable-next-line
function Backend:get_commit_info(id, directory, callback) callback(nil) end

---Retrieve the current checked out commit.
---@param directory string Project directory
---@param callback fun(commit?:string)
---@diagnostic disable-next-line
function Backend:get_current_commit(directory, callback) callback(nil) end

---Retrieve the diff for a given commit.
---@param id string Hash of the commit
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetdiff
---@diagnostic disable-next-line
function Backend:get_commit_diff(id, directory, callback) callback(nil) end

---Retrieve the diff of changes introduced by branch compared to head_branch.
---@param branch string Branch to diff
---@param head_branch string Branch to diff from
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetdiff
---@diagnostic disable-next-line
function Backend:get_branch_diff(branch, head_branch, directory, callback) callback(nil) end

---Retrieve the diff between head_branch and tag.
---@param tag string Tag to diff
---@param head_branch string Branch to diff from
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetdiff
---@diagnostic disable-next-line
function Backend:get_tag_diff(tag, head_branch, directory, callback) callback(nil) end

---Retrieve the contents of a file for a given commit.
---@param id? string Hash of the commit
---@param directory string Project directory
---@param file string File associated with the given commit
---@param callback plugins.scm.backend.ongetfile
---@diagnostic disable-next-line
---@param before? boolean Read from the commit's first parent
function Backend:get_commit_file(id, directory, file, callback, before)
  callback(nil, "Reading revision files is not supported by this backend.")
end

---Retrieve the entire project unified diff.
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetdiff
---@diagnostic disable-next-line
function Backend:get_diff(directory, callback) callback(nil) end

---Retrieve the unified diff for the given file.
---@param file string Absolute path to file
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetdiff
---@diagnostic disable-next-line
function Backend:get_file_diff(file, directory, callback) callback(nil) end

---Retrieve the current status of the given file.
---@param file string Absolute path to file
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetfilestatus
---@diagnostic disable-next-line
function Backend:get_file_status(file, directory, callback) callback("unchanged") end

---Retrieve the blame information for every line on a file.
---@param file string Absolute path to file
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetfileblame
---@diagnostic disable-next-line
function Backend:get_file_blame(file, directory, callback) callback(nil) end

---Retrieve insertion and deletion stats for an entire project.
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetstats
---@diagnostic disable-next-line
function Backend:get_stats(directory, callback) callback({inserts = 0, deletes = 0, modified = 0}) end

---Retrieve the status description for an entire repo.
---@param directory string Project directory
---@param callback plugins.scm.backend.ongetstatus
---@diagnostic disable-next-line
function Backend:get_status(directory, callback) callback(nil) end

---Create a new commit.
---@param directory string Project directory
---@param message string Commit message
---@param callback plugins.scm.backend.onnewcommit
---@diagnostic disable-next-line
function Backend:new_commit(directory, message, callback) callback(false, "not implemented") end

---Amend the current commit.
---@param directory string Project directory
---@param commit string Current commit hash
---@param message string Commit message
---@param callback plugins.scm.backend.onexecstatus
---@diagnostic disable-next-line
function Backend:amend_commit(directory, commit, message, callback) callback(false, "not implemented") end

---Pull latest changes.
---TODO: this is a WIP we should handle remote and branch
---@param directory string Project directory
---@param callback plugins.scm.backend.onexecstatus
---@param username? string
---@param password? string
---@param strategy? "merge"|"rebase"|"ff-only"
---@diagnostic disable-next-line
function Backend:pull(directory, callback, username, password, strategy) callback(false, "not implemented") end

---@class plugins.scm.backend.pushoptions
---@field remote string
---@field branch string Local branch
---@field target string Destination branch
---@field upstream? boolean Set upstream tracking
---@field lease? boolean Force with an explicit expected remote tip
---@field expected? string Expected remote tip for a force lease

---@class plugins.scm.backend.pushbranch
---@field name string
---@field remote? string Default push remote
---@field target string Default destination branch
---@field upstream? string Configured upstream reference

---@class plugins.scm.backend.pushtargets
---@field remotes table[]
---@field branches plugins.scm.backend.pushbranch[]
---@field branch? string Current local branch; nil for a detached checkout

---Read local push choices and defaults without contacting a remote.
---Return nil without an error to retain the backend's normal push workflow.
---@param directory string Project directory
---@param callback fun(targets?:plugins.scm.backend.pushtargets,errmsg?:string)
function Backend:get_push_targets(directory, callback) callback(nil) end

---Push local changes, optionally to an explicit remote and branch.
---@param directory string Project directory
---@param callback plugins.scm.backend.onexecstatus
---@param username? string
---@param password? string
---@param options? plugins.scm.backend.pushoptions
---@diagnostic disable-next-line
function Backend:push(directory, callback, username, password, options)
  callback(false, "not implemented")
end

---Fetch remote references without updating the current checkout.
---@param directory string Project directory
---@param callback plugins.scm.backend.onexecstatus
---@param prune? boolean Remove locally cached remote refs deleted upstream when supported
---@param username? string
---@param password? string
---@diagnostic disable-next-line
function Backend:fetch(directory, callback, prune, username, password) callback(false, "not implemented") end

---Report if fetch supports pruning refs deleted upstream.
---@return boolean
function Backend:supports_fetch_prune() return false end

---Report if a backend error can be retried after asking the user for credentials.
---@param errmsg? string
---@return boolean
function Backend:requires_credentials(errmsg) return false end

---Retrieve the username currently remembered by the backend, when available.
---@param directory string Project directory
---@param callback fun(username?:string)
---@diagnostic disable-next-line
function Backend:get_username(directory, callback) callback(nil) end

---Report if a backend error can be retried after choosing a pull strategy.
---@param errmsg? string
---@return boolean
function Backend:requires_pull_strategy(errmsg) return false end

---Report if a backend error means a rebase stopped for manual resolution.
---@param errmsg? string
---@return boolean
function Backend:requires_rebase_resolution(errmsg) return false end

---Report if a backend error means a cherry-pick stopped for manual resolution.
---@param errmsg? string
---@return boolean
function Backend:requires_cherry_pick_resolution(errmsg) return false end

---Set the backend's default pull strategy for this repository.
---@param directory string Project directory
---@param strategy "merge"|"rebase"|"ff-only"
---@param callback plugins.scm.backend.onexecstatus
---@diagnostic disable-next-line
function Backend:set_pull_strategy(directory, strategy, callback) callback(false, "not implemented") end

---Restore a file to its previous HEAD state before any changes.
---@param file string Absolute path to file
---@param directory string Project directory
---@param callback plugins.scm.backend.onexecstatus
---@diagnostic disable-next-line
function Backend:revert_file(file, directory, callback) callback(false, "not implemented") end

---Add a directory or file to repository
---@param path string Absolute path to file
---@param directory string Project directory
---@param callback plugins.scm.backend.onexecstatus
---@diagnostic disable-next-line
function Backend:add_path(path, directory, callback) callback(false, "not implemented") end

---Remove a file or directory from repository without deleting it.
---@param path string Absolute path to file
---@param directory string Project directory
---@param callback plugins.scm.backend.onexecstatus
---@diagnostic disable-next-line
function Backend:remove_path(path, directory, callback) callback(false, "not implemented") end

---Rename a path of a directory or file in the repository.
---@param from string Path to move
---@param to string Destination of from path
---@param directory string Project directory
---@param callback plugins.scm.backend.onexecstatus
---@diagnostic disable-next-line
function Backend:move_path(from, to, directory, callback) callback(false, "not implemented") end

---Optional repository tools. Unsupported operations fail explicitly.
---@return table<string,boolean>
function Backend:get_capabilities()
  return {}
end

---Initialize an existing directory without adding or committing its files.
---@param directory string
---@param callback plugins.scm.backend.onexecstatus
---@param options? table Backend-specific branch, repository and username
function Backend:init_repository(directory, callback, options)
  callback(false, "Initializing repositories is not supported.")
end

---Optional named input descriptors for repository initialization.
---@param directory string
---@return table[]
function Backend:get_init_options(directory)
  return {}
end

---@param directory string
---@param callback fun(remotes?:table[], errmsg?:string)
function Backend:get_remotes(directory, callback)
  callback(nil, "Remote management is not supported.")
end

---Create a named remote without fetching or changing the checkout.
---@param directory string
---@param name string
---@param url string
---@param callback plugins.scm.backend.onexecstatus
function Backend:add_remote(directory, name, url, callback)
  callback(false, "Adding remotes is not supported.")
end

---@param directory string
---@param name string
---@param url string Empty push URL restores fetch-URL fallback on Git
---@param push boolean Edit the push URL instead of the fetch URL
---@param callback plugins.scm.backend.onexecstatus
function Backend:set_remote_url(directory, name, url, push, callback)
  callback(false, "Editing remotes is not supported.")
end

---@param directory string
---@param name string
---@param new_name string
---@param callback plugins.scm.backend.onexecstatus
function Backend:rename_remote(directory, name, new_name, callback)
  callback(false, "Renaming remotes is not supported.")
end

---@param directory string
---@param name string
---@param callback plugins.scm.backend.onexecstatus
function Backend:remove_remote(directory, name, callback)
  callback(false, "Removing remotes is not supported.")
end

---@param directory string
---@param name string
---@param callback plugins.scm.backend.onexecstatus
function Backend:set_default_remote(directory, name, callback)
  callback(false, "Setting a default remote is not supported.")
end

---@param directory string
---@param remote string
---@param name string
---@param kind "branch"|"tag"
---@param callback fun(hash?:string, errmsg?:string)
function Backend:get_remote_ref_tip(directory, remote, name, kind, callback)
  callback(nil, "Remote references are not supported.")
end

---@param directory string
---@param callback fun(status?:table, errmsg?:string)
---@param limit? integer
function Backend:get_sync_history(directory, callback, limit)
  callback(nil, "This backend does not expose remote-tracking history.")
end

---@param directory string
---@param remote string
---@param name string
---@param kind "branch"|"tag"
---@param options table Includes optional target ref name
---@param callback plugins.scm.backend.onexecstatus
function Backend:push_ref(directory, remote, name, kind, options, callback)
  callback(false, "Selective remote ref operations are not supported.")
end

---@param source string
---@param target string
---@param directory string
---@param callback plugins.scm.backend.onexecstatus
---@param strategy? string
function Backend:merge_branch(source, target, directory, callback, strategy)
  callback(false, "Branch merging is not supported.")
end

---@param path string
---@param directory string
---@param callback fun(versions?:table<string,string>, errmsg?:string)
function Backend:get_conflict_versions(path, directory, callback)
  callback(nil, "Conflict versions are unavailable.")
end

---@param path? string
---@param directory string
---@param callback fun(diff?:string, errmsg?:string)
---@param options? table
function Backend:get_review_diff(path, directory, callback, options)
  if options and options.staged and path then
    self:get_staged_file_diff(path, directory, callback)
  elseif path then
    self:get_file_diff(path, directory, callback)
  else
    self:get_diff(directory, callback)
  end
end

---@param path string
---@param directory string
---@param callback fun(versions?:table, errmsg?:string)
---@param staged? boolean
function Backend:get_review_versions(path, directory, callback, staged)
  callback(nil, "Binary version comparison is not supported.")
end

---@param directory string
---@param query table
---@param callback fun(history?:table[], errmsg?:string)
---@param limit? integer
---@param target? string
function Backend:search_history(directory, query, callback, limit, target)
  self:get_review_history(directory, callback, target, limit)
end

---@param directory string
---@param callback fun(items?:table[], errmsg?:string)
function Backend:get_worktrees(directory, callback)
  callback(nil, "Worktrees are not supported.")
end

---@param directory string
---@param path string
---@param branch string
---@param callback plugins.scm.backend.onexecstatus
---@param new_branch? string Create this branch from branch when provided
function Backend:add_worktree(directory, path, branch, callback, new_branch)
  callback(false, "Worktrees are not supported.")
end

---@param directory string
---@param path string
---@param callback plugins.scm.backend.onexecstatus
function Backend:remove_worktree(directory, path, callback)
  callback(false, "Worktrees are not supported.")
end

---@param directory string
---@param callback fun(items?:table[], errmsg?:string)
function Backend:get_submodules(directory, callback)
  callback(nil, "Submodules are not supported.")
end

---@param directory string
---@param path string
---@param callback plugins.scm.backend.onexecstatus
function Backend:update_submodule(directory, path, callback)
  callback(false, "Submodules are not supported.")
end

---@param directory string
---@param callback fun(items?:table[], errmsg?:string)
function Backend:get_lfs_files(directory, callback)
  callback(nil, "LFS is not supported.")
end

---@param directory string
---@param callback plugins.scm.backend.onexecstatus
function Backend:fetch_lfs(directory, callback)
  callback(false, "LFS is not supported.")
end

---@param directory string
---@param plan table[] Oldest-to-newest pick/squash/drop instructions.
---@param callback fun(success:boolean, errmsg?:string, backup?:string)
function Backend:rewrite_history(directory, plan, callback)
  callback(false, "History rewriting is not supported.")
end

return Backend
