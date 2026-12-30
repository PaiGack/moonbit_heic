// Process-level glue: read / write / list files, run every input, and exit
// with the worst status seen. Kept separate from `@convert.convert` so the pure
// decision logic stays unit-testable.

///|
pub async fn write_out(text : String) -> Unit {
  @stdio.stdout.write(@utf8.encode(text)) catch {
    _ => ()
  }
}

///|
pub async fn write_err(text : String) -> Unit {
  @stdio.stderr.write(@utf8.encode(text)) catch {
    _ => ()
  }
}

///|
/// Write to a sibling temporary file, then rename it over `out_path` in one
/// step. A failed or interrupted write leaves no half-written output at the
/// destination and never touches an existing file there.
async fn write_atomic(out_path : String, bytes : Bytes) -> Result[Unit, Unit] {
  let nonce = match @env.rand(8) {
    Some(random) => {
      let digits = "0123456789abcdef".to_array()
      let sb = StringBuilder()
      for b in random {
        let v = b.to_int()
        sb.write_char(digits[v >> 4])
        sb.write_char(digits[v & 0xF])
      }
      sb.to_string()
    }
    None => "\{@env.now()}"
  }
  let tmp = "\{out_path}.tmp-\{nonce}"
  @fs.write_binary(tmp, bytes) catch {
    _ => {
      ignore(@fs.remove(tmp, allow_missing=true) catch { _ => () })
      return Err(())
    }
  }
  @fs.rename(tmp, out_path, replace=true) catch {
    _ => {
      ignore(@fs.remove(tmp, allow_missing=true) catch { _ => () })
      return Err(())
    }
  }
  Ok(())
}

///|
/// Terminate with one of the four documented codes. `@env.exit` is a clean
/// process exit: the message has already been written to stderr.
pub fn finish(code : Int32) -> Unit {
  @env.exit(code)
}

///|
/// One file, or every `.heic`/`.heif` directly inside a directory. A path
/// that is neither is an input error. Directory order is sorted so a batch
/// failure is reproducible.
async fn collect_input(path : String) -> Result[Array[String], String] {
  let kind = @fs.kind(path) catch { _ => return Err("cannot stat \{path}") }
  if kind == Directory {
    let names = @fs.readdir(path, sort=true) catch {
      _ => return Err("cannot list \{path}")
    }
    let out : Array[String] = []
    let base = path.trim_end(chars="/")
    for name in names {
      if @convert.is_heic_name(name) {
        out.push("\{base}/\{name}")
      }
    }
    Ok(out)
  } else {
    Ok([path])
  }
}

///|
/// Convert one input file, returning its exit status. Errors go to stderr and
/// are never swallowed: the message names the file and the reason.
async fn convert_one(
  path : String,
  out_path : String,
  opts : @convert.Options,
) -> Int32 {
  let data = @fs.read_binary(path) catch {
    _ => {
      write_err("heic2png: cannot read \{path}\n")
      return @convert.exit_input
    }
  }
  match @convert.convert(data, opts) {
    Ok(bytes) =>
      match write_atomic(out_path, bytes) {
        Ok(_) => @convert.exit_ok
        Err(_) => {
          write_err("heic2png: cannot write \{out_path}\n")
          @convert.exit_input
        }
      }
    Err(err) => {
      write_err("heic2png: \{path}: \{err.message()}\n")
      err.exit_code()
    }
  }
}

///|
/// Run the whole command. Returns the worst exit code across all inputs;
/// the caller turns it into a process status.
pub async fn run(opts : @convert.Options) -> Int32 {
  let files : Array[String] = []
  for path in opts.inputs {
    match collect_input(path) {
      Ok(more) =>
        for f in more {
          files.push(f)
        }
      Err(msg) => {
        write_err("heic2png: \{msg}\n")
        return @convert.exit_input
      }
    }
  }
  if files.length() == 0 {
    write_err("heic2png: no HEIC/HEIF files found in the inputs\n")
    return @convert.exit_input
  }
  if files.length() > 1 && opts.output is Some(_) {
    write_err("heic2png: -o is only valid with a single input\n")
    return @convert.exit_input
  }
  let mut worst = @convert.exit_ok
  if files.length() == 1 {
    for f in files {
      let out_path = match opts.output {
        None => @convert.default_output(f, opts.format)
        Some(p) => p
      }
      if out_path == f {
        write_err("heic2png: output path must differ from the input path\n")
        return @convert.exit_input
      }
      let code = convert_one(f, out_path, opts)
      if code > worst {
        worst = code
      }
    }
  } else {
    // Directory / multi-file batch: cap concurrency with a task group. Every
    // input gets its own default output name; the worst status wins.
    let results = Array::make(files.length(), @convert.exit_ok)
    @async.with_task_group() <| tg => {
      let sem = @async.Semaphore(opts.jobs)
      for i, f in files {
        sem.acquire()
        tg.spawn_bg(allow_failure=true) <| () => {
          defer sem.release()
          let out_path = @convert.default_output(f, opts.format)
          let code = convert_one(f, out_path, opts) catch {
            _ => {
              write_err("heic2png: \{f}: conversion failed\n")
              @convert.exit_decode
            }
          }
          results[i] = code
        }
      }
    }
    for code in results {
      if code > worst {
        worst = code
      }
    }
  }
  worst
}
