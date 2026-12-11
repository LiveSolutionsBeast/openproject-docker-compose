# frozen_string_literal: true

Gem::Specification.new do |s|
  s.name        = 'openproject-request-portal'
  s.version     = '1.0.0'
  s.authors     = ['Live Solutions']
  s.email       = ['anthony@livesolutionsnow.com']
  s.summary     = 'Request portal for OpenProject — simplified form for users to submit requests'
  s.description = 'Adds a /request route where users can submit bug reports, feature requests, ' \
                  'and questions. Submissions create Work Packages in the Requests project with ' \
                  'custom fields. Part of the AI-powered request-to-delivery pipeline.'
  s.license     = 'GPL-3.0-or-later'
  s.required_ruby_version = '>= 3.1'

  s.files = Dir['lib/**/*', 'app/**/*', 'config/**/*']
  s.require_paths = ['lib']
end