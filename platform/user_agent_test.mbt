test "user agent identifies Moder with build version" {
  assert_eq(@platform.user_agent(), "Moder/" + @platform.build_version)
  assert_eq(@platform.user_agent().has_prefix("Moder/"), true)
}
