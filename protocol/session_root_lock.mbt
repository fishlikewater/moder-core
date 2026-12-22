priv enum SessionRootLockResult {
  SessionRootLocked
  SessionRootContended
  SessionRootFailed
}

async fn Server::acquire_session_root_lock(self : Server) -> SessionRootLockResult {
  if !self.session_root_lock_enabled || self.session_root_lock is Some(_) {
    return SessionRootLocked
  }
  let root = @platform.normalize_path(self.session_root)
  let _ = try @fs.mkdir(@platform.to_os_path(root), recursive=true, allow_existing=true) catch {
    _ => return SessionRootFailed
  }
  let lock_path = @platform.path_join(root, ".moder-core.lock")
  let file = try @fs.open(
    @platform.to_os_path(lock_path),
    mode=@fs.ReadWrite,
    create_mode=@fs.OpenOrCreate,
    permission=0o600,
  ) catch {
    _ => return SessionRootFailed
  }
  let lock_mode = if self.is_custom_agent() { @fs.Exclusive } else { @fs.Shared }
  let locked = try file.try_lock(lock_mode) catch {
    _ => {
      file.close()
      return SessionRootFailed
    }
  }
  if locked {
    self.session_root_lock = Some(file)
    SessionRootLocked
  } else {
    file.close()
    SessionRootContended
  }
}

pub fn Server::close_session_root_lock(self : Server) -> Unit {
  match self.session_root_lock {
    Some(file) => {
      self.session_root_lock = None
      file.close()
    }
    None => ()
  }
}
