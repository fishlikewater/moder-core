fn png_fixture_bytes() -> Bytes {
  Bytes::from_array([
    b'\x89',
    b'P',
    b'N',
    b'G',
    b'\x0D',
    b'\x0A',
    b'\x1A',
    b'\x0A',
    b'p',
    b'n',
    b'g',
  ])
}

fn jpeg_fixture_bytes() -> Bytes {
  Bytes::from_array([b'\xFF', b'\xD8', b'\xFF', b'j', b'p', b'e', b'g'])
}

fn media_test_config(
  port : UInt16,
  api_key : String,
) -> @model.ProviderConfig {
  let headers : Map[String, String] = Map([])
  headers.set("X-Custom-Secret", "header-secret")
  {
    id: "p1",
    kind: "openai-compatible",
    base_url: "http://127.0.0.1:" + port.to_string() + "/v1",
    api_key,
    models: [],
    headers,
  }
}

fn media_test_request() -> @media.ImageGenerationRequest {
  {
    model_id: "img-1",
    prompt: "draw a cat",
    count: 1,
    size: None,
    quality: None,
  }
}

async test "image adapter stores b64_json images and sends bounded request fields" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured_paths : Array[String] = []
    let captured_bodies : Array[Json] = []
    let captured_auth : Array[String] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(request, conn) {
        captured_paths.push(request.path)
        match request.headers.get(@http.CaseInsensitiveString("Authorization")) {
          Some(value) => captured_auth.push(value)
          None => ()
        }
        captured_bodies.push(@json.parse(conn.text.read_all()))
        conn.send_response(200, "OK")
        conn.text.write(
          "{\"data\":[{\"b64_json\":\"" +
          @base64.encode(png_fixture_bytes()) +
          "\"},{\"b64_json\":\"" +
          @base64.encode(jpeg_fixture_bytes()) +
          "\"}]}",
        )
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-media-b64-")
    defer {
      @async.protect_from_cancel(async fn() {
        let _ = try @fs.remove(
          @platform.to_os_path(root),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      })
    }
    let config = media_test_config(port, "sk-test-secret")
    let request : @media.ImageGenerationRequest = {
      model_id: "img-1",
      prompt: "draw a cat",
      count: 2,
      size: Some("1024x1024"),
      quality: Some("high"),
    }
    let outcome = @media.generate_image(
      config,
      request,
      root,
      "job_b64",
      fn() { false },
    )
    match outcome {
      Ok(images) => {
        assert_eq(images.length(), 2)
        assert_eq(images[0].mime_type, "image/png")
        assert_eq(images[1].mime_type, "image/jpeg")
        assert_eq(
          @fs.read_binary(@platform.to_os_path(images[0].artifact_path)),
          png_fixture_bytes(),
        )
        assert_eq(
          @fs.read_binary(@platform.to_os_path(images[1].artifact_path)),
          jpeg_fixture_bytes(),
        )
        let metadata = @media.GeneratedImage::to_json(images[0]).stringify()
        assert_eq(metadata.contains("base64"), false)
        assert_eq(metadata.contains("sk-test-secret"), false)
      }
      _ => fail("expected b64 image success")
    }
    assert_eq(captured_paths.length(), 1)
    assert_eq(captured_paths[0], "/v1/images/generations")
    assert_eq(captured_auth[0], "Bearer sk-test-secret")
    match captured_bodies[0] {
      Object(body) => {
        assert_eq(body.get("model"), Some(Json::string("img-1")))
        assert_eq(body.get("prompt"), Some(Json::string("draw a cat")))
        assert_eq(body.get("n"), Some(Json::number(2.0)))
        assert_eq(body.get("size"), Some(Json::string("1024x1024")))
        assert_eq(body.get("quality"), Some(Json::string("high")))
      }
      _ => fail("captured request body must be an object")
    }
  })
}

async test "image adapter downloads URL images without provider credentials" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut download_has_auth = false
    let mut download_has_custom_secret = false
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(request, conn) {
        if request.path == "/download/0" {
          if request.headers.get(
            @http.CaseInsensitiveString("Authorization"),
          ) is Some(_) {
            download_has_auth = true
          }
          if request.headers.get(
            @http.CaseInsensitiveString("X-Custom-Secret"),
          ) is Some(_) {
            download_has_custom_secret = true
          }
          conn.send_response(200, "OK")
          conn.write(png_fixture_bytes())
          conn.end_response()
        } else {
          let _ = conn.text.read_all()
          conn.send_response(200, "OK")
          conn.text.write(
            "{\"data\":[{\"url\":\"http://127.0.0.1:" +
            port.to_string() +
            "/download/0\"}]}",
          )
          conn.end_response()
        }
      })
    })
    let root = @fs.tmpdir(prefix="moder-media-url-")
    defer {
      @async.protect_from_cancel(async fn() {
        let _ = try @fs.remove(
          @platform.to_os_path(root),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      })
    }
    let config = media_test_config(port, "sk-test-secret")
    let outcome = @media.generate_image(
      config,
      media_test_request(),
      root,
      "job_url",
      fn() { false },
    )
    match outcome {
      Ok(images) => {
        assert_eq(images.length(), 1)
        let bytes = @fs.read_binary(@platform.to_os_path(images[0].artifact_path))
        assert_eq(bytes, png_fixture_bytes())
      }
      _ => fail("expected URL image success")
    }
    assert_eq(download_has_auth, false)
    assert_eq(download_has_custom_secret, false)
  })
}

async test "image adapter surfaces quota failure without retry or secrets" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        requests = requests + 1
        conn.send_response(429, "Too Many Requests")
        conn.text.write(
          "{\"error\":{\"code\":\"insufficient_quota\",\"message\":\"quota exhausted for sk-test-secret header-secret\"}}",
        )
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-media-quota-")
    defer {
      @async.protect_from_cancel(async fn() {
        let _ = try @fs.remove(
          @platform.to_os_path(root),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      })
    }
    let config = media_test_config(port, "sk-test-secret")
    let outcome = @media.generate_image(
      config,
      media_test_request(),
      root,
      "job_quota",
      fn() { false },
    )
    match outcome {
      Failed(failure) => {
        assert_eq(failure.category, "insufficient_quota")
        assert_eq(failure.retryable, false)
        assert_eq(failure.status, 429)
        assert_eq(failure.provider_code, Some("insufficient_quota"))
        assert_eq(failure.message.contains("余额或额度不足"), true)
        assert_eq(failure.message.contains("sk-test-secret"), false)
        assert_eq(failure.message.contains("header-secret"), false)
      }
      _ => fail("expected quota failure")
    }
    assert_eq(requests, 1)
  })
}

async test "image adapter retries explicit rate limit failures" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        requests = requests + 1
        if requests == 1 {
          let headers : Map[@http.CaseInsensitiveString, String] = Map([])
          headers.set(@http.CaseInsensitiveString("Retry-After"), "0")
          conn.send_response(429, "Too Many Requests", extra_headers=headers)
          conn.text.write(
            "{\"error\":{\"code\":\"rate_limit_exceeded\",\"message\":\"slow down\"}}",
          )
        } else {
          conn.send_response(200, "OK")
          conn.text.write(
            "{\"data\":[{\"b64_json\":\"" +
            @base64.encode(png_fixture_bytes()) +
            "\"}]}",
          )
        }
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-media-retry-")
    defer {
      @async.protect_from_cancel(async fn() {
        let _ = try @fs.remove(
          @platform.to_os_path(root),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      })
    }
    let config = media_test_config(port, "sk-test-secret")
    let outcome = @media.generate_image(
      config,
      media_test_request(),
      root,
      "job_retry",
      fn() { false },
    )
    match outcome {
      Ok(images) => assert_eq(images.length(), 1)
      _ => fail("expected retry to succeed")
    }
    assert_eq(requests, 2)
  })
}

async test "image adapter rejects unsafe URLs and stops before cancelled calls" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        requests = requests + 1
        conn.send_response(200, "OK")
        conn.text.write("{\"data\":[{\"url\":\"file:///tmp/image.png\"}]}")
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-media-invalid-")
    defer {
      @async.protect_from_cancel(async fn() {
        let _ = try @fs.remove(
          @platform.to_os_path(root),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      })
    }
    let config = media_test_config(port, "sk-test-secret")
    let invalid = @media.generate_image(
      config,
      media_test_request(),
      root,
      "job_invalid",
      fn() { false },
    )
    match invalid {
      Failed(failure) => {
        assert_eq(failure.category, "invalid_response")
        assert_eq(failure.retryable, false)
      }
      _ => fail("expected invalid URL failure")
    }
    let before = requests
    let cancelled = @media.generate_image(
      config,
      media_test_request(),
      root,
      "job_cancel",
      fn() { true },
    )
    match cancelled {
      Cancelled => ()
      _ => fail("expected cancellation before request")
    }
    assert_eq(requests, before)
  })
}

async test "image adapter rejects corrupt or excessive outputs and rolls back only its own files" {
  let root = @fs.tmpdir(prefix="moder-media-invalid-output-")
  defer @async.protect_from_cancel(async fn() {
    @fs.remove(root, recursive=true, allow_missing=true)
  })
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let config = media_test_config(http_server.local_addr().port, "sk-test-secret")
    let item = "{\"b64_json\":\"" + @base64.encode(png_fixture_bytes()) + "\"}"
    let pair = "{\"data\":[" + item + "," + item + "]}"
    let mut body = ""
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        requests += 1
        conn.send_response(200, "OK")
        conn.text.write(body)
        conn.end_response()
      })
    })
    let dir = @platform.path_join(root, "artifacts/images")
    for bad in [
      "{\"data\":[{\"b64_json\":\"!?!!\"}]}",
      "{\"data\":[{\"b64_json\":\"aGVsbG8=\"}]}",
      "{\"data\":[{\"url\":\"https://name:password@example.invalid/a.png\"}]}",
      pair,
    ] {
      body = bad
      match @media.generate_image(config, media_test_request(), root, "bad", () => false) {
        Failed(failure) => {
          assert_eq(failure.category, "invalid_response")
          assert_eq(failure.retryable, false)
        }
        _ => fail("expected invalid image rejection")
      }
      assert_eq(@fs.exists(dir), false)
    }
    body = "{\"error\":{\"code\":\"invalid_input\",\"message\":\"bad data:image/png;base64,iVBORw0KGgpwbmc=\"}}"
    match @media.generate_image(config, media_test_request(), root, "bad", () => false) {
      Failed(failure) => {
        assert_eq(failure.message.contains("iVBORw0KGgpwbmc"), false)
        assert_eq(failure.message.contains("data:image"), false)
      }
      _ => fail("expected safe provider error")
    }
    body = pair
    @fs.mkdir(dir, recursive=true)
    let existing = @platform.path_join(dir, "job-2.png")
    @fs.write_text(existing, "old")
    let request = { ..media_test_request(), count: 2 }
    match @media.generate_image(config, request, root, "job", () => false) {
      Failed(failure) => assert_eq(failure.category, "artifact_error")
      _ => fail("must not overwrite existing artifacts")
    }
    assert_eq(@fs.read_text(existing), "old")
    assert_eq(@fs.exists(@platform.path_join(dir, "job-1.png")), false)
    assert_eq(@fs.exists(existing + ".tmp"), false)
    assert_eq(requests, 6)
  })
}

async test "image adapter cancels an in-flight request without writing files" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut cancelled = false
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        @async.sleep(400)
        conn.send_response(200, "OK")
        conn.text.write(
          "{\"data\":[{\"b64_json\":\"" +
          @base64.encode(png_fixture_bytes()) +
          "\"}]}",
        )
        conn.end_response()
      })
    })
    group.spawn_bg(no_wait=true, async fn() {
      @async.sleep(40)
      cancelled = true
    })
    let root = @fs.tmpdir(prefix="moder-media-cancel-")
    defer {
      @async.protect_from_cancel(async fn() {
        let _ = try @fs.remove(
          @platform.to_os_path(root),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      })
    }
    let config = media_test_config(port, "sk-test-secret")
    let outcome = @media.generate_image(
      config,
      media_test_request(),
      root,
      "job_cancel_live",
      fn() { cancelled },
    )
    match outcome {
      Cancelled => ()
      _ => fail("expected in-flight cancellation")
    }
    let images_dir = @platform.path_join(
      @platform.path_join(root, "artifacts"),
      "images",
    )
    assert_eq(@fs.exists(@platform.to_os_path(images_dir)), false)
  })
}

async test "image timeout does not resubmit a potentially billed generation" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let config = media_test_config(http_server.local_addr().port, "sk-test-secret")
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        requests += 1
        @async.sleep(10000)
      })
    })
    let root = @fs.tmpdir(prefix="moder-media-timeout-")
    defer @async.protect_from_cancel(async fn() {
      @fs.remove(root, recursive=true, allow_missing=true)
    })
    match @media.generate_image(config, media_test_request(), root, "timeout", () => false, timeout_ms=300) {
      Failed(failure) => {
        assert_eq(failure.category, "network_error")
        assert_eq(failure.retryable, false)
        assert_eq(failure.message.contains("超时"), true)
      }
      _ => fail("expected timeout failure")
    }
    assert_eq(requests, 1)
  })
}
