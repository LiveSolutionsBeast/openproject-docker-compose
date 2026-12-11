# frozen_string_literal: true

require 'open_project/hook'

module OpenProject
  module RequestPortal
    # Hook listener. CSS is inlined directly in the views via a shared partial,
    # so we don't need to inject anything into the page head.
    # This class exists solely to register the hook listener; it's a no-op.
    class Hooks < OpenProject::Hook::ViewListener
      def view_layouts_base_html_head(_context = {})
        ''
      end
    end
  end
end