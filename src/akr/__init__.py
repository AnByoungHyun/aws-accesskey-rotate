"""AWS access key rotation (AccessKey-Rotate).

Modules, from the bottom up:
  paths       file locations (tests point them at a temp folder)
  rules       fixed values, input rules and guard messages
  report      log lines and macOS notifications
  awscli      the AWS CLI and the identity check
  fileio      atomic file writes
  credentials ~/.aws/credentials sections
  awsconfig   ~/.aws/config sections
  settings    settings.json (auto rotation, period, check time)
  lock        one rotation at a time
  status      read-only state and guards of a key profile
  tags        IAM user tags
  rotation    rotate one profile, with rollback
  profiles    register, edit and delete profiles
  cli         command line (one handler per command)

Modules call each other through the module (``awscli.aws(...)``), never through names copied with ``from ... import``,
so a replaced function or path is seen everywhere.
"""
