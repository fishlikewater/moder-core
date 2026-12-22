async fn main {
  let argv = @env.args()
  let code = @core.run_cli(argv)
  @env.exit(code)
}
