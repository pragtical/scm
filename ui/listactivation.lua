local ListBox = require "widget.listbox"

---Share row activation between keyboard and double-click on current Widget.
---Keep double-click actions working with older Widget releases.
---@param list widget.listbox
---@param activate fun(list:widget.listbox, index:integer, data:any)
return function(list, activate)
  if ListBox.on_row_activate then
    list.on_row_activate = activate
    return
  end

  local on_mouse_pressed = list.on_mouse_pressed
  list.on_mouse_pressed = function(self, button, x, y, clicks)
    local handled = on_mouse_pressed(self, button, x, y, clicks)
    if handled and not self.is_scrolling and button == "left" and clicks > 1 then
      local index = self:get_row_at_position(x, y)
      if index then
        self:set_selected(index)
        activate(self, index, self:get_row_data(index))
      end
    end
    return handled
  end
end
