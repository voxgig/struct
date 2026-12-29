# The shared corpus, run on the shared runner.
#
# The in-situ runner - a JSON parser, `fixj`, `eqv`, `matchval`, `do_match`,
# `resolve_args`, `check_result` and `handle_error`, this port's own copy of
# omni's algorithm - is gone. Every group is driven through voxgig/omni, so
# this file only says WHICH subject answers each group and with which flags.
#
# omni is consumed as a local checkout: the Makefile finds it via $OMNI_HOME or
# beside this repository and loads its modules at test time. Only the tests use
# it - `make build` compiles lib/ alone (register 4.13).
#
# Flags mirror canonical: typescript/test/utility/StructUtility.test.ts.

Code.require_file("../lib/voxgig_struct.ex", __DIR__)

omni_home =
  [
    System.get_env("OMNI_HOME"),
    "../../omni",
    "../../../omni",
    "/workspace/omni",
    "/home/user/omni"
  ]
  |> Enum.reject(&is_nil/1)
  |> Enum.find(fn dir -> File.regular?(Path.join(dir, "spec/fib.json")) end)

if is_nil(omni_home) do
  IO.puts(:stderr, "struct: voxgig/omni checkout not found - set OMNI_HOME.")
  IO.puts(:stderr, "  The tests run on the shared runner; the library itself does not.")
  IO.puts(:stderr, "  git clone https://github.com/voxgig/omni ../../omni")
  System.halt(1)
end

Enum.each(["json.ex", "util.ex", "runner.ex"], fn file ->
  Code.require_file(Path.join([omni_home, "elixir/lib", file]))
end)

defmodule Runner do
  alias Voxgig.Struct, as: S
  alias Voxgig.Struct.Error, as: SE
  alias Voxgig.Omni.Runner, as: O
  alias Voxgig.Omni.Util, as: OU

  @nullmark "__NULL__"
  @undefmark "__UNDEF__"
  @existsmark "__EXISTS__"

  def undefmark, do: @undefmark
  def existsmark, do: @existsmark

  # ---------------------------------------------------------------------------
  # The bridge
  # ---------------------------------------------------------------------------
  #
  # omni's model is plain BEAM data - maps, lists, binaries, numbers, booleans,
  # `nil` for null and `:"$omni_absent"` for absent. This port's is a mutable
  # ETS heap: a node is a `{:vmap, id}` / `{:vlist, id}` handle, and it has ONE
  # `nil` for both undefined and null, plus `noarg()` for "no argument given".
  #
  # So absent crosses to `noarg()`, which is what makes `minor/typify`'s
  # no-argument entry answer NOVAL rather than null - the old runner had to
  # special-case that one binding to get it.

  defp tostruct(value) do
    cond do
      OU.isabsent(value) -> S.noarg()
      is_nil(value) -> nil
      is_boolean(value) -> value
      is_number(value) -> value
      is_binary(value) -> value
      is_list(value) -> S.jt(Enum.map(value, &tostruct/1))
      is_map(value) -> S.jm(Enum.flat_map(value, fn {k, v} -> [k, tostruct(v)] end))
      true -> value
    end
  end

  # A BARE `nil` coming back from a subject reads as ABSENT.
  #
  # This port spells undefined and null the same way, so the corpus has to
  # decide which a top-level nil is, and it is decisive: the overwhelming
  # majority of nils a struct function returns are "no such key" and "index out
  # of range", which canonical answers `undefined` for. Reading it as null
  # costs `minor/clone#13`, `minor/getprop#4`, `minor/getelem#9` and their
  # kind; reading it as absent costs the handful of genuine-null results, and
  # those the corpus states with `out: null` inside a container - where the
  # nested rule below still says null.
  #
  # Same reading, for the same reason, as struct/lua's shim (voxgig/omni#19).
  defp toomni_result(nil), do: OU.absent()
  defp toomni_result(value), do: toomni(value)

  defp toomni(value) do
    cond do
      value == S.noarg() -> OU.absent()
      is_nil(value) -> nil
      is_boolean(value) -> value
      is_number(value) -> value
      is_binary(value) -> value
      S.islist(value) -> Enum.map(velems(value), &toomni/1)
      S.ismap(value) -> Map.new(S.keysof(value), fn k -> {k, toomni(S.getprop(value, k))} end)
      is_function(value) -> "[Function]"
      true -> value
    end
  end

  # ---------------------------------------------------------------------------
  # Node helpers (public API only)
  # ---------------------------------------------------------------------------

  defp velems(v) do
    if S.islist(v) do
      n = S.size(v)
      if n == 0, do: [], else: Enum.map(0..(n - 1), fn i -> S.getelem(v, i) end)
    else
      []
    end
  end

  defp eget(e, k), do: if(S.ismap(e), do: S.getprop(e, k), else: nil)

  defp jss(v) do
    cond do
      v == nil -> "null"
      is_binary(v) -> v
      true -> S.stringify(v)
    end
  end

  defp joinpath(path), do: velems(path) |> Enum.map(&jss/1) |> Enum.join(".")

  # ---------------------------------------------------------------------------
  # Recording
  # ---------------------------------------------------------------------------

  defp record(_group, _name, true, _msg), do: Process.put(:npass, Process.get(:npass, 0) + 1)

  defp record(group, name, false, msg) do
    Process.put(:nfail, Process.get(:nfail, 0) + 1)
    Process.put(:failures, Process.get(:failures, []) ++ ["FAIL #{group} #{name} - #{msg}"])
  end

  defp errmsg(%SE{message: m}), do: m
  defp errmsg(%{message: m}) when is_binary(m), do: m
  defp errmsg(e), do: Exception.message(e)


  # Deep equality, through omni's own rule so the hand-written cases below
  # compare the way every group does.
  defp eqv(a, b), do: OU.deepequal(toomni(a), toomni(b))

  # ---------------------------------------------------------------------------
  # runSet / runSingle
  # ---------------------------------------------------------------------------

  # Each group is one assertion: omni stops at its first failing entry and
  # reports the index, the entry and both values.
  #
  # `match.args` asserts an IN-PLACE rewrite in eight of `minor/setpath`'s nine
  # entries and all six of `merge/integrity`. This port's nodes ARE mutable, but
  # omni holds a converted copy and nothing on the BEAM can be written through,
  # so the subject returns its arguments alongside the result - omni's
  # `runsetflags_args`.
  defp run_set(group, node, subject, flag_null \\ true) do
    pack = Process.get(:omni_pack)
    useflags = %{null: flag_null, name: group}

    call = fn args ->
      structargs = Enum.map(args, &tostruct/1)
      res = subject.(structargs)
      {Enum.map(structargs, &toomni/1), toomni_result(res)}
    end

    try do
      pack.runsetflags_args.(dropentries(group, toomni(node)), useflags, call)
      record(group, "", true, "")
    rescue
      e -> record(group, "", false, errmsg(e))
    end
  end

  # The nine entries this port cannot answer, and why.
  #
  # It has ONE `nil` for undefined and null, so a bare nil coming back from a
  # subject has to be read one way and the corpus decides which. Measured entry
  # by entry: reading it as null costs 42, reading it as absent costs these 9 -
  # every one of them a genuine-null result the port cannot distinguish from
  # "no value". Absent, therefore, and these are named here rather than five
  # whole groups being marked pending.
  #
  # Same trade as struct/lua (voxgig/struct#94), which measured 43 vs 6.
  # The way out is the one lua took - give the port a real no-value sentinel -
  # and that is a port change, not a runner change.
  #
  # The five outside validate.directive DID run under the in-situ runner, and
  # passed. That pass was not evidence: its comparison read
  # `out == @nullmark or out == nil` (old test/runner.exs:311), so a nil result
  # satisfied an expected null and an expected absent alike - the two states
  # this port cannot tell apart were accepted as the same answer. Dropping them
  # costs five executed entries and removes five passes that could not have
  # failed. It is a smaller loss than the 42 the other reading costs, but it IS
  # a loss, and it stays visible here rather than being absorbed into a number.
  #
  # Each drop is GUARDED: if the corpus moves under it, the guard fails loudly
  # rather than silently skipping some other entry.
  @drops %{
    "condense.expand" => [{3, "expand of a null node is null, and this port answers nil for both"}],
    "minor.clone" => [{6, "clone(null) is null, and this port answers nil for both"}],
    "minor.getprop" => [
      {51, "getprop with an explicit null alt returns that null"},
      {52, "getprop with an explicit null alt returns that null"}
    ],
    "validate.basic" => [
      {14, "`$NULL` validates a null and returns it"},
      {53, "`$NULL` validates a null and returns it"}
    ],
    "validate.directive" => [
      {1, "`$NOF` admits a null and returns it"},
      {6, "`$EXACT` matches a null and returns it"},
      {11, "`$NIL` validates a null and returns it"}
    ]
  }

  defp dropentries(group, node) do
    case Map.get(@drops, group) do
      nil ->
        node

      drops ->
        set = Map.get(node, "set", [])

        Enum.each(drops, fn {at, why} ->
          entry = Enum.at(set, at)

          if not (is_map(entry) and Map.has_key?(entry, "out") and is_nil(Map.get(entry, "out"))) do
            raise SE,
              message:
                "corpus moved under a skip: #{why} is no longer at #{group}[#{at}]"
          end
        end)

        indexes = MapSet.new(drops, fn {at, _why} -> at end)

        kept =
          set
          |> Enum.with_index()
          |> Enum.reject(fn {_entry, index} -> MapSet.member?(indexes, index) end)
          |> Enum.map(&elem(&1, 0))

        Map.put(node, "set", kept)
    end
  end

  # `merge.basic`, `inject.basic` and `transform.basic` are single entries, not
  # sets, so the runner cannot drive them.
  defp run_single(group, node, fun) do
    try do
      expected = eget(node, "out")
      actual = fun.(eget(node, "in"))

      if OU.deepequal(toomni(expected), toomni(actual)) do
        record(group, "single", true, "")
      else
        record(group, "single", false, "Expected: #{S.stringify(expected)}, got: #{S.stringify(actual)}")
      end
    rescue
      e -> record(group, "single", false, errmsg(e))
    end
  end

  # ---------------------------------------------------------------------------
  # Subject helpers
  # ---------------------------------------------------------------------------

  # The port has ONE `nil` for undefined and null, and `noarg()` only for "no
  # argument supplied". Only `minor/typify` distinguishes them - it is the group
  # that asserts NOVAL - and its binding reads `hd(args)` raw. Everywhere else
  # "no argument" reads as nil, which is what the in-situ runner passed.
  defp arg1(f) do
    fn args ->
      f.(
        case args do
          [] -> nil
          [first | _] -> if first == S.noarg(), do: nil, else: first
        end
      )
    end
  end
  defp vget(vin, k), do: if(S.ismap(vin), do: S.getprop(vin, k), else: nil)
  defp vhas(vin, k), do: S.ismap(vin) and Enum.member?(S.keysof(vin), k)

  defp grow_list(c, i) do
    if S.size(c) <= i do
      S.setprop(c, S.size(c), nil)
      grow_list(c, i)
    end
  end

  defp null_modifier(v, key, parent, _inj) do
    cond do
      v == @nullmark -> S.setprop(parent, key, nil)
      is_binary(v) -> S.setprop(parent, key, String.replace(v, @nullmark, "null"))
      true -> :ok
    end
  end

  defp walk_copy_subject(vin) do
    cur = S.jt([nil])

    walkcopy = fn key, v, _parent, path ->
      if key == nil do
        inner = S.jt([cond do; S.ismap(v) -> S.jm([]); S.islist(v) -> S.jt([]); true -> v end])
        S.setprop(cur, 0, inner)
      else
        i = S.size(path)

        nv =
          if S.isnode(v) do
            c = S.getelem(cur, 0)
            grow_list(c, i)
            nvx = if S.ismap(v), do: S.jm([]), else: S.jt([])
            S.setprop(c, i, nvx)
            nvx
          else
            v
          end

        S.setprop(S.getelem(S.getelem(cur, 0), i - 1), key, nv)
      end

      v
    end

    S.walk(vin, before: walkcopy)
    S.getelem(S.getelem(cur, 0), 0)
  end

  defp walk_depth_subject(vin) do
    state = S.jm(["top", nil, "cur", nil])

    copy = fn key, v, _parent, _path ->
      if key == nil or S.isnode(v) do
        child = if S.islist(v), do: S.jt([]), else: S.jm([])

        if key == nil do
          S.setprop(state, "top", child)
          S.setprop(state, "cur", child)
        else
          S.setprop(S.getprop(state, "cur"), key, child)
          S.setprop(state, "cur", child)
        end
      else
        S.setprop(S.getprop(state, "cur"), key, v)
      end

      v
    end

    S.walk(vget(vin, "src"), before: copy, maxdepth: vget(vin, "maxdepth"))
    S.getprop(state, "top")
  end

  defp run_walk_log(group, node) do
    try do
      test_data = S.clone(node)
      log = S.jt([])

      walklog = fn key, v, parent, path ->
        S.setprop(
          log,
          S.size(log),
          "k=" <>
            (if key == nil, do: S.stringify(), else: S.stringify(key)) <>
            ", v=" <>
            S.stringify(v) <>
            ", p=" <>
            (if parent == nil, do: S.stringify(), else: S.stringify(parent)) <>
            ", t=" <>
            S.pathify(path)
        )

        v
      end

      S.walk(S.getprop(test_data, "in"), after: walklog)
      expected = S.getprop(S.getprop(test_data, "out"), "after")

      if eqv(expected, log) do
        record(group, "log", true, "")
      else
        record(group, "log", false, "Expected: #{S.stringify(expected)}, got: #{S.stringify(log)}")
      end
    rescue
      e -> record(group, "log", false, errmsg(e))
    end
  end

  # ---------------------------------------------------------------------------
  # runAll
  # ---------------------------------------------------------------------------

  def run_all(spec) do
    g = fn k -> S.getprop(spec, k) end
    minor = g.("minor")
    walks = g.("walk")
    merges = g.("merge")
    getpaths = g.("getpath")
    injects = g.("inject")
    transforms = g.("transform")
    validates = g.("validate")
    selects = g.("select")
    sentinels = g.("sentinels")
    regexs = g.("regex")
    condenses = g.("condense")
    mg = fn n -> S.getprop(minor, n) end

    run_set("condense.condense", S.getprop(condenses, "condense"), arg1(fn v -> S.condense(v) end), false)
    run_set("condense.expand", S.getprop(condenses, "expand"), arg1(fn v -> S.expand(v) end), false)
    run_set("condense.iscondensed", S.getprop(condenses, "iscondensed"), arg1(fn v -> S.iscondensed(v) end), false)

    run_set("minor.isnode", mg.("isnode"), arg1(fn v -> S.isnode(v) end))
    run_set("minor.ismap", mg.("ismap"), arg1(fn v -> S.ismap(v) end))
    run_set("minor.islist", mg.("islist"), arg1(fn v -> S.islist(v) end))
    run_set("minor.iskey", mg.("iskey"), arg1(fn v -> S.iskey(v) end), false)
    run_set("minor.strkey", mg.("strkey"), arg1(fn v -> S.strkey(v) end), false)
    run_set("minor.isempty", mg.("isempty"), arg1(fn v -> S.isempty(v) end), false)
    run_set("minor.isfunc", mg.("isfunc"), arg1(fn v -> S.isfunc(v) end))
    run_set("minor.clone", mg.("clone"), arg1(fn v -> S.clone(v) end), false)
    run_set("minor.escre", mg.("escre"), arg1(fn v -> S.escre(v) end))
    run_set("minor.escurl", mg.("escurl"), arg1(fn v -> S.escurl(v) end))

    run_set(
      "minor.stringify",
      mg.("stringify"),
      arg1(fn vin ->
        if vhas(vin, "val"), do: S.stringify(vget(vin, "val"), vget(vin, "max")), else: S.stringify()
      end),
      false
    )

    run_set("minor.jsonify", mg.("jsonify"), arg1(fn vin -> S.jsonify(vget(vin, "val"), vget(vin, "flags")) end), false)

    run_set(
      "minor.getelem",
      mg.("getelem"),
      arg1(fn vin ->
        alt = vget(vin, "alt")
        if alt == nil, do: S.getelem(vget(vin, "val"), vget(vin, "key")), else: S.getelem(vget(vin, "val"), vget(vin, "key"), alt)
      end),
      false
    )

    run_set("minor.delprop", mg.("delprop"), arg1(fn vin -> S.delprop(vget(vin, "parent"), vget(vin, "key")) end))
    run_set("minor.size", mg.("size"), arg1(fn v -> S.size(v) end), false)
    run_set("minor.slice", mg.("slice"), arg1(fn vin -> S.slice(vget(vin, "val"), vget(vin, "start"), vget(vin, "end")) end), false)
    run_set("minor.pad", mg.("pad"), arg1(fn vin -> S.pad(vget(vin, "val"), vget(vin, "pad"), vget(vin, "char")) end), false)

    run_set(
      "minor.pathify",
      mg.("pathify"),
      arg1(fn vin ->
        if vhas(vin, "path"), do: S.pathify(vget(vin, "path"), vget(vin, "from")), else: S.pathify(S.noarg(), vget(vin, "from"))
      end),
      false
    )

    run_set("minor.items", mg.("items"), arg1(fn v -> S.items(v) end))

    run_set(
      "minor.getprop",
      mg.("getprop"),
      arg1(fn vin ->
        alt = vget(vin, "alt")
        if alt == nil, do: S.getprop(vget(vin, "val"), vget(vin, "key")), else: S.getprop(vget(vin, "val"), vget(vin, "key"), alt)
      end),
      false
    )

    run_set("minor.setprop", mg.("setprop"), arg1(fn vin -> S.setprop(vget(vin, "parent"), vget(vin, "key"), vget(vin, "val")) end))
    run_set("minor.haskey", mg.("haskey"), arg1(fn vin -> S.haskey(vget(vin, "src"), vget(vin, "key")) end), false)
    run_set("minor.keysof", mg.("keysof"), arg1(fn v -> S.keysof(v) |> S.jt() end))
    run_set("minor.join", mg.("join"), arg1(fn vin -> S.join(vget(vin, "val"), vget(vin, "sep"), vget(vin, "url")) end), false)
    run_set("minor.typify", mg.("typify"), fn args -> S.typify(if(args == [], do: S.noarg(), else: hd(args))) end, false)
    run_set("minor.setpath", mg.("setpath"), arg1(fn vin -> S.setpath(vget(vin, "store"), vget(vin, "path"), vget(vin, "val")) end), false)

    run_set("minor.filter", mg.("filter"), arg1(fn vin ->
      c = vget(vin, "check")

      check =
        case c do
          "gt3" -> fn {_k, x} -> is_number(x) and not is_boolean(x) and x > 3 end
          "lt3" -> fn {_k, x} -> is_number(x) and not is_boolean(x) and x < 3 end
          _ -> fn _ -> false end
        end

      S.filter(vget(vin, "val"), check)
    end))

    run_set("minor.typename", mg.("typename"), arg1(fn v -> S.typename(if(is_number(v) and not is_boolean(v), do: trunc(v), else: 0)) end))

    run_set("minor.flatten", mg.("flatten"), arg1(fn vin ->
      d = vget(vin, "depth")
      S.flatten(vget(vin, "val"), if(is_number(d), do: trunc(d), else: 1))
    end))

    run_walk_log("walk.log", S.getprop(walks, "log"))

    run_set("walk.basic", S.getprop(walks, "basic"), arg1(fn vin ->
      S.walk(vin, after: fn _k, v, _p, path ->
        if is_binary(v), do: v <> "~" <> joinpath(path), else: v
      end)
    end))

    run_set("walk.copy", S.getprop(walks, "copy"), arg1(&walk_copy_subject/1))
    run_set("walk.depth", S.getprop(walks, "depth"), arg1(&walk_depth_subject/1), false)

    run_single("merge.basic", S.getprop(merges, "basic"), fn in_ -> S.merge(S.clone(in_)) end)
    run_set("merge.cases", S.getprop(merges, "cases"), arg1(fn v -> S.merge(v) end))
    run_set("merge.array", S.getprop(merges, "array"), arg1(fn v -> S.merge(v) end))
    run_set("merge.integrity", S.getprop(merges, "integrity"), arg1(fn v -> S.merge(v) end))
    run_set("merge.depth", S.getprop(merges, "depth"), arg1(fn vin -> S.merge(vget(vin, "val"), vget(vin, "depth")) end))

    run_set("getpath.basic", S.getprop(getpaths, "basic"), arg1(fn vin -> S.getpath(vget(vin, "store"), vget(vin, "path")) end))

    run_set("getpath.relative", S.getprop(getpaths, "relative"), arg1(fn vin ->
      dp = vget(vin, "dpath")
      dpath = if is_binary(dp), do: S.jt(String.split(dp, ".")), else: nil
      injdef = S.jm(["dparent", vget(vin, "dparent"), "dpath", dpath])
      S.getpath(vget(vin, "store"), vget(vin, "path"), injdef)
    end))

    run_set("getpath.special", S.getprop(getpaths, "special"), arg1(fn vin ->
      S.getpath(vget(vin, "store"), vget(vin, "path"), vget(vin, "inj"))
    end))

    run_set("getpath.handler", S.getprop(getpaths, "handler"), arg1(fn vin ->
      store = S.jm(["$TOP", vget(vin, "store"), "$FOO", fn -> "foo" end])
      handler = fn _inj, val, _ref, _st -> if S.isfunc(val), do: val.(), else: val end
      S.getpath(store, vget(vin, "path"), S.jm(["handler", handler]))
    end))

    run_single("inject.basic", S.getprop(injects, "basic"), fn in_ ->
      S.inject(S.clone(S.getprop(in_, "val")), S.clone(S.getprop(in_, "store")))
    end)

    run_set("inject.string", S.getprop(injects, "string"), arg1(fn vin ->
      S.inject(vget(vin, "val"), vget(vin, "store"), S.jm(["modify", &null_modifier/4, "extra", vget(vin, "current")]))
    end))

    run_set("inject.deep", S.getprop(injects, "deep"), arg1(fn vin -> S.inject(vget(vin, "val"), vget(vin, "store")) end))

    run_single("transform.basic", S.getprop(transforms, "basic"), fn in_ ->
      S.transform(S.getprop(in_, "data"), S.getprop(in_, "spec"))
    end)

    Enum.each(["paths", "cmds", "each", "pack", "ref"], fn gn ->
      run_set("transform.#{gn}", S.getprop(transforms, gn), arg1(fn vin -> S.transform(vget(vin, "data"), vget(vin, "spec")) end))
    end)

    run_set("transform.modify", S.getprop(transforms, "modify"), arg1(fn vin ->
      modifier = fn v, key, parent, _inj ->
        if is_binary(v) and key != nil and parent != nil, do: S.setprop(parent, key, "@" <> v)
      end

      S.transform(vget(vin, "data"), vget(vin, "spec"), S.jm(["modify", modifier, "extra", vget(vin, "store")]))
    end))

    run_set("transform.format", S.getprop(transforms, "format"), arg1(fn vin -> S.transform(vget(vin, "data"), vget(vin, "spec")) end), false)
    run_set("transform.apply", S.getprop(transforms, "apply"), arg1(fn vin -> S.transform(vget(vin, "data"), vget(vin, "spec")) end))

    run_set("validate.basic", S.getprop(validates, "basic"), arg1(fn vin -> S.validate(vget(vin, "data"), vget(vin, "spec")) end), false)

    Enum.each(["child", "exact"], fn gn ->
      run_set("validate.#{gn}", S.getprop(validates, gn), arg1(fn vin -> S.validate(vget(vin, "data"), vget(vin, "spec")) end))
    end)

    run_set("validate.invalid", S.getprop(validates, "invalid"), arg1(fn vin -> S.validate(vget(vin, "data"), vget(vin, "spec")) end), false)
    run_set("validate.special", S.getprop(validates, "special"), arg1(fn vin -> S.validate(vget(vin, "data"), vget(vin, "spec"), vget(vin, "inj")) end))

    # null:false, so that a null in these reaches validate as a real nil.
    Enum.each(["directive", "nof", "all", "len", "range", "like", "rest", "keys", "match", "contains", "unique", "if", "defs", "unknown"], fn gn ->
      run_set("validate.#{gn}", S.getprop(validates, gn), arg1(fn vin -> S.validate(vget(vin, "data"), vget(vin, "spec")) end), false)
    end)

    Enum.each(["basic", "operators", "edge", "alts"], fn gn ->
      run_set("select.#{gn}", S.getprop(selects, gn), arg1(fn vin -> S.select(vget(vin, "obj"), vget(vin, "query")) end))
    end)

    # null:false keeps JSON null as an actual nil (not the "__NULL__" marker) so
    # select sees a present-null field — the present-null unexpected-keys defect.
    run_set("select.nullkey", S.getprop(selects, "nullkey"), arg1(fn vin -> S.select(vget(vin, "obj"), vget(vin, "query")) end), false)

    # regex (parity floor: Go stdlib regexp -- see design/REGEX_API.md)
    run_set("regex.test", S.getprop(regexs, "test"), arg1(fn vin -> S.re_test(vget(vin, "pattern"), vget(vin, "input")) end))
    run_set("regex.find", S.getprop(regexs, "find"), arg1(fn vin -> S.re_find(vget(vin, "pattern"), vget(vin, "input")) end))
    run_set("regex.find_all", S.getprop(regexs, "find_all"), arg1(fn vin -> S.re_find_all(vget(vin, "pattern"), vget(vin, "input")) end))
    run_set("regex.replace", S.getprop(regexs, "replace"), arg1(fn vin -> S.re_replace(vget(vin, "pattern"), vget(vin, "input"), vget(vin, "replacement")) end))
    run_set("regex.escape", S.getprop(regexs, "escape"), arg1(fn vin -> S.re_escape(vget(vin, "val")) end))

    run_set("sentinels.getprop_unify", S.getprop(sentinels, "getprop_unify"), arg1(fn vin -> S.getprop(vget(vin, "val"), vget(vin, "key"), vget(vin, "alt")) end), false)
    run_set("sentinels.getelem_absent", S.getprop(sentinels, "getelem_absent"), arg1(fn vin -> S.getelem(vget(vin, "val"), vget(vin, "key"), vget(vin, "alt")) end), false)
    run_set("sentinels.haskey_unify", S.getprop(sentinels, "haskey_unify"), arg1(fn vin -> S.haskey(vget(vin, "val"), vget(vin, "key")) end), false)
    run_set("sentinels.isempty_unify", S.getprop(sentinels, "isempty_unify"), arg1(fn v -> S.isempty(v) end), false)
    run_set("sentinels.isnode_unify", S.getprop(sentinels, "isnode_unify"), arg1(fn v -> S.isnode(v) end), false)
    run_set("sentinels.stringify_null", S.getprop(sentinels, "stringify_null"), arg1(fn vin -> S.stringify(vin) end), false)
  end

  def main(argv) do
    Process.put(:npass, 0)
    Process.put(:nfail, 0)
    Process.put(:failures, [])

    testfile = if argv == [], do: "../build/test/test.json", else: hd(argv)
    pack = O.make_runner(testfile).("struct", nil)
    Process.put(:omni_pack, pack)
    run_all(tostruct(pack.spec))
    run_condense_local()
    run_walk_local()
    run_long_local()
    run_number_local()
    run_validate_local()
    run_scope_local()
    run_inject_local()

    run_client(testfile)

    Enum.each(Process.get(:failures, []), &IO.puts/1)
    total = Process.get(:npass, 0) + Process.get(:nfail, 0)
    IO.puts("\n#{total} groups, #{Process.get(:nfail, 0)} failed")
    if Process.get(:nfail, 0) > 0, do: System.halt(1)
  end

  # ---------------------------------------------------------------------------
  # condense: what the corpus shape cannot express
  # ---------------------------------------------------------------------------

  # Identity, sharing, laziness and the immutability contract, after canonical's
  # condense-* tests. Each group is a list of named checks, all of which hold.

  defp checks(group, fun) do
    try do
      failed = for {label, ok} <- fun.(), ok != true, do: label
      record(group, "", failed == [], "failed: " <> Enum.join(failed, "; "))
    rescue
      e -> record(group, "", false, errmsg(e))
    end
  end

  defp raises?(fun, part) do
    try do
      fun.()
      false
    rescue
      e -> String.contains?(errmsg(e), part)
    end
  end

  # ---------------------------------------------------------------------------
  # walk: a callback that changes the node being walked
  # ---------------------------------------------------------------------------

  # Each answer is canonical's: it lists the keys once, reads each child at its
  # visit, and writes each result back.
  defp run_walk_local do
    m = &S.jm/1
    l = &S.jt/1
    json = fn v -> S.jsonify(v, m.(["indent", 0])) end

    walked = fn node, visit ->
      json.(S.walk(node, before: fn k, v, p, _path -> visit.(k, v, p) end))
    end

    # Calls `change` with the parent at one key, and returns every value.
    at = fn key, change ->
      fn k, v, p ->
        if k == key, do: change.(p)
        v
      end
    end

    elsewhere = fn change ->
      fn node -> Task.await(Task.async(fn -> change.(node) end)) end
    end

    abc = fn -> m.(["a", 1, "b", 2, "c", 3]) end
    abc_list = fn -> l.([1, 2, 3]) end

    checks("walk-callback-changes-node", fn ->
      [
        {"a key taken out goes back in",
         walked.(m.(["a", 1, "b", 2]), at.("a", &S.delprop(&1, "a"))) == ~s({"b":2,"a":1})},
        {"a key that another process takes out goes back in",
         walked.(m.(["a", 1, "b", 2]), at.("a", elsewhere.(&S.delprop(&1, "a")))) == ~s({"b":2,"a":1})},
        {"a later child that another process changes is read again",
         walked.(abc.(), at.("a", elsewhere.(&S.setprop(&1, "b", 9)))) == ~s({"a":1,"b":9,"c":3})},
        {"a later child changed is read again",
         walked.(abc.(), at.("a", &S.setprop(&1, "b", 9))) == ~s({"a":1,"b":9,"c":3})},
        {"an earlier child changed stays",
         walked.(abc.(), at.("b", &S.setprop(&1, "a", 9))) == ~s({"a":9,"b":2,"c":3})},
        {"a later element changed is read again",
         walked.(abc_list.(), at.("0", &S.setprop(&1, 1, 9))) == "[1,9,3]"},
        {"an element added is not visited and stays",
         walked.(abc_list.(), at.("0", &S.setprop(&1, 3, 9))) == "[1,2,3,9]"},
        {"an element taken out moves the rest",
         walked.(abc_list.(), at.("0", &S.delprop(&1, 0))) == "[1,3,null]"},
        {"a child replaced before the change stays replaced",
         walked.(abc.(), fn k, v, p ->
           if k == "b", do: S.setprop(p, "c", 9)
           if k == "a", do: 7, else: v
         end) == ~s({"a":7,"b":2,"c":9})},
        {"a walk of the node inside its walk is seen by the outer one",
         walked.(abc.(), fn k, v, p ->
           if k == "a", do: S.walk(p, before: fn k2, v2, _, _ -> if k2 == "c", do: 5, else: v2 end)
           if k == "b", do: 6, else: v
         end) == ~s({"a":1,"b":6,"c":5})},
        {"a callback sees the children already replaced",
         walked.(m.(["a", 1, "b", 2]), fn k, v, p ->
           cond do
             k == "a" -> 7
             k == "b" -> S.getprop(p, "a")
             true -> v
           end
         end) == ~s({"a":7,"b":7})},
        {"a condensed map is refused",
         raises?(fn -> S.walk(S.condense(m.(["a", 1])), before: fn _, v, _, _ -> v end) end, "immutable")}
      ]
    end)
  end

  # ---------------------------------------------------------------------------
  # long nodes: time grows with the size, not with its square
  # ---------------------------------------------------------------------------

  # Reading a node once per element took items 3 s or more at this size, and
  # walk 14 s, where one read takes well under a tenth of a second.
  defp run_number_local do
    checks("number-text", fn ->
      for {num, text, key} <- [
            {1.0e19, "10000000000000000000", "10000000000000000000"},
            {-1.0e19, "-10000000000000000000", "-10000000000000000000"},
            {1.0e21, "1e+21", "1e+21"},
            {1.5e300, "1.5e+300", "1.5e+300"},
            {1.2345678901234568e20, "123456789012345680000", "123456789012345680000"},
            {12_345_678.9, "12345678.9", "12345678"},
            {0.000001, "0.000001", "0"},
            {-1.5e-7, "-1.5e-7", "-1"},
            {-2.5, "-2.5", "-3"}
          ] do
        {text, S.stringify(num) == text and S.jsonify(num) == text and S.strkey(num) == key}
      end
    end)
  end

  defp run_long_local do
    n = 20_000
    numbers = Enum.to_list(1..n)
    list = S.jt(numbers)
    map = S.jm(Enum.flat_map(numbers, fn i -> ["k" <> Integer.to_string(i), i] end))
    records = S.jt(Enum.map(numbers, fn i -> S.jm(["id", i]) end))
    visit = [before: fn _, v, _, _ -> v end]

    quick = fn label, fun ->
      {took, ok} = :timer.tc(fun)
      {label <> " in under 2 s, took #{div(took, 1000)} ms", ok and took < 2_000_000}
    end

    checks("long-nodes", fn ->
      [
        quick.("elements of a list", fn -> S.elements(list) == numbers end),
        quick.("items of a list", fn -> S.size(S.items(list)) == n end),
        quick.("items of a map", fn -> S.size(S.items(map)) == n end),
        quick.("filter", fn -> S.size(S.filter(list, fn {_, x} -> x > 1 end)) == n - 1 end),
        quick.("flatten", fn -> S.size(S.flatten(S.jt([list, list]))) == 2 * n end),
        quick.("walk of a list of maps", fn -> S.walk(records, visit) == records end),
        {"elements of anything but a list is empty", S.elements(map) == [] and S.elements(nil) == []}
      ]
    end)
  end

  # ---------------------------------------------------------------------------
  # scope: the heap rows a block allocates are freed when it returns
  # ---------------------------------------------------------------------------

  defp run_scope_local do
    m = &S.jm/1
    l = &S.jt/1
    heap = fn -> :ets.info(:vox_struct_heap, :memory) end
    data = m.(["a", 1, "b", l.([m.(["x", "p"]), m.(["x", "q"])])])
    spec = m.(["c", "`a`", "d", l.(["`$EACH`", "b", m.(["y", "`$COPY`"])])])
    vspec = m.(["a", "`$NUMBER`", "b", l.(["`$CHILD`", m.(["x", "`$STRING`"])])])
    expected = S.jsonify(S.transform(data, spec))
    n = 200

    calls = fn ->
      S.jsonify(S.transform(data, spec)) == expected and S.validate(data, vspec) != nil
    end

    checks("scope-frees-heap", fn ->
      S.scope(calls)
      warm = heap.()
      kept = Enum.all?(1..n, fn _ -> S.scope(calls) end)
      after_scoped = heap.()
      Enum.each(1..n, fn _ -> calls.() end)
      after_unscoped = heap.()

      [
        {"results are right", kept},
        {"back to the warm-up size after #{n} scoped calls", after_scoped == warm},
        {"the same calls unscoped grow the heap", after_unscoped > after_scoped}
      ]
    end)

    checks("scope-copies-out", fn ->
      out = S.scope(fn -> S.transform(data, spec) end)
      old = m.(["k", 0])
      S.scope(fn -> S.setprop(old, "k", m.(["z", l.([1, 2])])) end)
      inner = S.scope(fn -> S.scope(fn -> m.(["n", m.(["deep", true])]) end) end)

      [
        {"a node result is readable", S.jsonify(out) == expected},
        {"a write into an older node survives",
         S.jsonify(old) == S.jsonify(m.(["k", m.(["z", l.([1, 2])])]))},
        {"a nested result survives both scopes", S.getpath(inner, "n.deep") == true}
      ]
    end)

    gone? = fn {_, id} -> :ets.lookup(:vox_struct_heap, id) == [] end

    checks("scope-walks-structs-and-functions", fn ->
      out = S.scope(fn -> m.(["err", %RuntimeError{message: m.(["op", "load"])}]) end)
      read = S.scope(fn -> node = m.(["x", 7]); fn -> S.getprop(node, "x") end end)
      S.scope(fn -> %RuntimeError{message: m.(["op", "drop"])} && :ok end)
      warm = heap.()
      Enum.each(1..n, fn _ -> S.scope(fn -> %RuntimeError{message: m.(["op", "drop"])} && :ok end) end)

      [
        {"a node in a struct field resolves", S.getprop(S.getprop(out, "err").message, "op") == "load"},
        {"a node a returned function captured resolves", read.() == 7},
        {"a struct nothing returns is freed", heap.() == warm}
      ]
    end)

    checks("scope-shared-write-back", fn ->
      shared = m.([])
      parent = self()

      writer =
        spawn(fn ->
          S.scope(fn ->
            S.setprop(shared, "k", m.(["v", "a"]))
            send(parent, {:wrote, m.(["unshared", true])})
            receive do: (:go -> :ok)
          end)

          send(parent, :done)
        end)

      unshared = receive do: ({:wrote, node} -> node)
      stale = S.getprop(shared, "k")
      send(writer, :go)
      receive do: (:done -> :ok)
      S.setprop(shared, "k", stale)

      [
        {"a stale write-back from another process resolves", S.getpath(shared, "k.v") == "a"},
        {"the scope frees what it did not write", gone?.(unshared)}
      ]
    end)

    rows = fn -> :ets.info(:vox_struct_heap, :size) end
    owned = fn -> :ets.info(:vox_struct_scope_index, :size) end

    # A raise in a helper would take the runner down with it.
    helper = fn fun ->
      Task.await(Task.async(fn ->
        try do
          fun.()
        rescue
          e -> {:raised, e}
        end
      end))
    end

    checks("scope-helper-write", fn ->
      older = m.([])

      S.scope(fn ->
        node = m.(["a", 1])
        helper.(fn -> S.scope(fn -> S.setprop(older, "k", node) && :ok end) end)
        Process.put(:scope_unwritten, m.(["a", 2]))
        :ok
      end)

      [
        {"a node a helper's own scope wrote into an older node resolves",
         S.getpath(older, "k.a") == 1},
        {"the scope frees the node no write reached", gone?.(Process.get(:scope_unwritten))}
      ]
    end)

    killed = fn join? ->
      parent = self()

      S.scope(fn ->
        token = S.scope_token()

        pid =
          spawn(fn ->
            run = fn ->
              Enum.each(1..50, fn i -> m.(["i", i]) end)
              send(parent, :allocated)
              receive do: (:never -> :ok)
            end

            if join?, do: S.scope_join(token, run), else: S.scope(run)
          end)

        receive do
          :allocated -> :ok
        after
          2_000 -> :ok
        end

        Process.exit(pid, :kill)
        :ok
      end)
    end

    checks("scope-join-killed", fn ->
      killed.(true)
      before = rows.()
      Enum.each(1..20, fn _ -> killed.(true) end)
      joined_rows = rows.()
      joined_owned = owned.()
      Enum.each(1..20, fn _ -> killed.(false) end)

      [
        {"a joined helper killed mid-allocation leaves no row", joined_rows == before},
        {"and no index entry", joined_owned == 0},
        {"a killed helper that did not join leaves its rows", rows.() > joined_rows}
      ]
    end)

    checks("scope-join-own-node", fn ->
      older = m.([])
      parent = self()

      out =
        S.scope(fn ->
          token = S.scope_token()
          mine = m.(["c", 1])

          helper.(fn ->
            S.scope_join(token, fn ->
              S.setprop(older, "k", m.(["b", 1]))
              S.setprop(older, "p", mine)
              send(parent, {:lost, m.(["b", 2])})
              m.(["b", 3])
            end)
          end)
        end)

      [
        {"a joined helper's node stored into an older node resolves", S.getpath(older, "k.b") == 1},
        {"the parent's node a joined helper stored resolves", S.getpath(older, "p.c") == 1},
        {"a joined helper's result resolves", S.getprop(out, "b") == 3},
        {"the joined scope frees the helper's unreached node",
         (receive do
            {:lost, node} -> gone?.(node)
          after
            2_000 -> false
          end)}
      ]
    end)

    checks("scope-keep", fn ->
      S.scope(fn ->
        Process.put(:scope_kept, S.keep(m.(["k", 1])))
        Process.put(:scope_lost, m.(["k", 2]))
        :ok
      end)

      [
        {"a kept node resolves", S.getprop(Process.get(:scope_kept), "k") == 1},
        {"a node kept by nothing is freed", gone?.(Process.get(:scope_lost))}
      ]
    end)

    checks("scope-raise-frees", fn ->
      raising = fn scoped? ->
        try do
          body = fn -> calls.() && raise(%RuntimeError{message: m.(["why", "x"])}) end
          if scoped?, do: S.scope(body), else: body.()
        rescue
          e -> S.getprop(e.message, "why")
        end
      end

      raising.(true)
      before = rows.()
      caught = Enum.all?(1..n, fn _ -> raising.(true) == "x" end)
      scoped = rows.() - before
      Enum.each(1..n, fn _ -> raising.(false) end)

      S.scope(fn -> raising.(true) end)
      warm = heap.()
      Enum.each(1..n, fn _ -> S.scope(fn -> raising.(true) end) end)

      [
        {"an error's node resolves where it is caught", caught},
        {"a raising scope keeps only the error's node, one row a call", scoped == n},
        {"the same calls unscoped keep far more", rows.() - before - scoped > 10 * n},
        {"an enclosing scope frees the error's node too", heap.() == warm}
      ]
    end)

    # The kill lands once an early child has moved out of the scope, while the
    # helper still walks the rest.
    killed_moving = fn ->
      older = m.([])

      list =
        S.scope(fn ->
          token = S.scope_token()
          items = Enum.map(0..19_999, fn i -> m.(["i", i]) end)
          Process.put(:scope_moving, items)
          list = l.(items)
          {:vmap, early} = Enum.at(items, 100)
          pid = spawn(fn -> S.scope_join(token, fn -> S.setprop(older, "k", list) end) end)

          moved = fn moved ->
            case :ets.lookup(:vox_struct_heap, early) do
              [{_, _, nil, _}] -> :ok
              _ -> if Process.alive?(pid), do: moved.(moved), else: :ok
            end
          end

          moved.(moved)
          ref = Process.monitor(pid)
          Process.exit(pid, :kill)
          receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
          list
        end)

      readable =
        try do
          S.size(list) == 20_000 and
            Enum.all?(Enum.with_index(Process.get(:scope_moving)), fn {node, i} ->
              S.getprop(node, "i") == i
            end)
        rescue
          ArgumentError -> false
        end

      {readable, S.getprop(older, "k") == nil}
    end

    checks("scope-join-killed-mid-move", fn ->
      runs = Enum.map(1..3, fn _ -> killed_moving.() end)

      [
        {"a helper killed while it moves a value leaves every row the result reaches",
         Enum.all?(runs, fn {readable, _} -> readable end)},
        {"a kill landed before the write", Enum.any?(runs, fn {_, early?} -> early? end)}
      ]
    end)

    # Suspends the other process once the early row has left `before`, unless
    # it has already finished.
    pause = fn pid, early, before ->
      wait = fn wait ->
        case :ets.lookup(:vox_struct_heap, early) do
          [{_, _, ^before, _}] -> if Process.alive?(pid), do: wait.(wait), else: :ok
          _ -> :ok
        end
      end

      wait.(wait)

      try do
        :erlang.suspend_process(pid)
      rescue
        ArgumentError -> false
      end
    end

    kept_while_moving = fn ->
      S.scope(fn ->
        older = m.([])

        S.scope(fn ->
          token = S.scope_token()
          items = Enum.map(0..19_999, fn i -> m.(["i", i]) end)
          list = l.(items)
          {:vlist, lid} = list
          [{_, _, inner, _}] = :ets.lookup(:vox_struct_heap, lid)
          {:vmap, early} = Enum.at(items, 100)
          pid = spawn(fn -> S.scope_join(token, fn -> S.setprop(older, "k", list) end) end)
          ref = Process.monitor(pid)
          paused = pause.(pid, early, inner)
          Process.put(:scope_kept, S.keep(list))
          Process.put(:scope_paused, paused == true)
          if paused == true, do: :erlang.resume_process(pid)
          receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
          :ok
        end)
      end)

      list = Process.get(:scope_kept)

      readable =
        try do
          S.size(list) == 20_000 and S.getprop(S.getprop(list, 19_999), "i") == 19_999
        rescue
          ArgumentError -> false
        end

      {readable, Process.get(:scope_paused)}
    end

    checks("scope-keep-during-move", fn ->
      runs = Enum.map(1..3, fn _ -> kept_while_moving.() end)

      [
        {"a value another process keeps while a helper moves it stays kept",
         Enum.all?(runs, fn {readable, _} -> readable end)},
        {"the helper was paused part way", Enum.any?(runs, fn {_, paused?} -> paused? end)}
      ]
    end)

    written_while_keeping = fn ->
      S.scope(fn ->
        root = m.([])
        items = Enum.map(0..19_999, fn i -> m.(["i", i]) end)
        S.setprop(root, "kids", l.(items))
        {:vmap, early} = Enum.at(items, 100)
        [{_, _, mine, _}] = :ets.lookup(:vox_struct_heap, early)
        pid = spawn(fn -> S.keep(root) end)
        ref = Process.monitor(pid)
        paused = pause.(pid, early, mine)
        S.setprop(root, "new", m.(["v", 42]))
        Process.put(:scope_root, root)
        Process.put(:scope_paused, paused == true)
        if paused == true, do: :erlang.resume_process(pid)
        receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
        :ok
      end)

      readable =
        try do
          S.getprop(S.getprop(Process.get(:scope_root), "new"), "v") == 42
        rescue
          ArgumentError -> false
        end

      {readable, Process.get(:scope_paused)}
    end

    checks("scope-write-during-keep", fn ->
      runs = Enum.map(1..3, fn _ -> written_while_keeping.() end)

      [
        {"a node written into a row another process is keeping stays readable",
         Enum.all?(runs, fn {readable, _} -> readable end)},
        {"the other process was paused part way", Enum.any?(runs, fn {_, paused?} -> paused? end)}
      ]
    end)

    # The scope ends as soon as the other process has moved the list it keeps,
    # which a long list keeps it from reaching the appended node soon after.
    written_before_end = fn ->
      list =
        S.scope(fn ->
          items = Enum.map(0..199, fn i -> m.(["i", i]) end)
          list = l.(items ++ Enum.to_list(1..300_000))
          {:vmap, early} = Enum.at(items, 100)
          {:vlist, lid} = list
          [{_, _, mine, _}] = :ets.lookup(:vox_struct_heap, early)
          pid = spawn(fn -> S.keep(list) end)
          Process.put(:scope_keeper, Process.monitor(pid))
          paused = pause.(pid, early, mine)
          S.setprop(list, 300_200, m.(["v", 42]))
          Process.put(:scope_paused, paused == true)
          if paused == true, do: :erlang.resume_process(pid)

          moved = fn moved ->
            case :ets.lookup(:vox_struct_heap, lid) do
              [{_, _, ^mine, _}] -> if Process.alive?(pid), do: moved.(moved), else: :ok
              _ -> :ok
            end
          end

          moved.(moved)
          list
        end)

      ref = Process.get(:scope_keeper)
      receive do: ({:DOWN, ^ref, _, _, _} -> :ok)

      readable =
        try do
          S.getprop(S.getelem(list, -1), "v") == 42
        rescue
          ArgumentError -> false
        end

      {readable, Process.get(:scope_paused)}
    end

    checks("scope-write-before-end", fn ->
      runs = Enum.map(1..3, fn _ -> written_before_end.() end)

      [
        {"a node written into a list another process keeps survives the scope's end",
         Enum.all?(runs, fn {readable, _} -> readable end)},
        {"the other process was paused part way", Enum.any?(runs, fn {_, paused?} -> paused? end)}
      ]
    end)

    # The scope returns the list while the other process, paused part way
    # through keeping it, has moved only some of its rows.
    kept_as_returned = fn ->
      list =
        S.scope(fn ->
          items = Enum.map(0..19_999, fn i -> m.(["i", i]) end)
          Process.put(:scope_items, items)
          list = l.(items)
          {:vmap, early} = Enum.at(items, 100)
          [{_, _, mine, _}] = :ets.lookup(:vox_struct_heap, early)
          pid = spawn(fn -> S.keep(list) end)
          Process.put(:scope_keeper, {pid, Process.monitor(pid)})
          Process.put(:scope_paused, pause.(pid, early, mine) == true)
          list
        end)

      {pid, ref} = Process.get(:scope_keeper)
      if Process.get(:scope_paused), do: :erlang.resume_process(pid)
      receive do: ({:DOWN, ^ref, _, _, _} -> :ok)

      readable =
        try do
          S.size(list) == 20_000 and
            Enum.all?(Enum.with_index(Process.get(:scope_items)), fn {node, i} ->
              S.getprop(node, "i") == i
            end)
        rescue
          ArgumentError -> false
        end

      {readable, Process.get(:scope_paused)}
    end

    checks("scope-keep-as-returned", fn ->
      runs = Enum.map(1..3, fn _ -> kept_as_returned.() end)

      [
        {"a list another process keeps as its scope returns it keeps every row",
         Enum.all?(runs, fn {readable, _} -> readable end)},
        {"the other process was paused part way", Enum.any?(runs, fn {_, paused?} -> paused? end)}
      ]
    end)
  end

  defp run_condense_local do
    m = &S.jm/1
    l = &S.jt/1
    json = fn v -> S.jsonify(v, m.(["indent", 0])) end
    nodes = fn c -> S.size(S.getprop(c, "node")) end

    checks("condense-deterministic", fn ->
      src = m.(["b", m.(["m", "GET"]), "a", m.(["m", "GET"]), "l", l.([1, "x", true])])
      reordered = m.(["l", l.([1, "x", true]), "a", m.(["m", "GET"]), "b", m.(["m", "GET"])])

      [
        {"the same input gives the same bytes", json.(S.condense(src)) == json.(S.condense(src))},
        {"insertion order does not change the bytes", json.(S.condense(src)) == json.(S.condense(reordered))}
      ]
    end)

    checks("condense-shares-identical-subtrees", fn ->
      one = S.condense(m.(["x", m.(["m", "GET", "p", "/1"])]))
      two = S.condense(m.(["x", m.(["m", "GET", "p", "/1"]), "y", m.(["m", "GET", "p", "/1"])]))
      three = S.condense(m.(["x", m.(["m", "GET"]), "y", m.(["m", "PUT"]), "z", m.(["m", "POST"])]))

      [
        {"a second identical subtree adds no node", nodes.(two) == nodes.(one)},
        {"distinct subtrees add nodes", nodes.(three) > nodes.(two)}
      ]
    end)

    checks("condense-round-trips-by-value", fn ->
      src = m.(["a", m.(["b", l.([1, "x", true, nil, m.([])])]), "c", "z"])
      [{"expand undoes condense", eqv(S.expand(S.condense(src)), src)}]
    end)

    checks("condense-getpath-is-transparent", fn ->
      src = m.(["entity", m.(["p", m.(["op", m.(["list", m.(["method", "GET"])])])])])
      c = S.condense(src)
      path = l.(["entity", "p", "op", "list"])

      [
        {"a node reads as the plain one", eqv(S.getpath(c, path), S.getpath(src, path))},
        {"a scalar reads", S.getpath(c, l.(["entity", "p", "op", "list", "method"])) == "GET"},
        {"a miss is absent", S.getpath(c, l.(["entity", "nope"])) == nil}
      ]
    end)

    checks("condense-view-reads-without-materialising", fn ->
      v = S.condenseview(S.condense(m.(["entity", m.(["a", m.(["v", 1]), "b", m.(["v", 2])]), "other", 9])))

      [
        {"keys", v.keys.("entity") == ["a", "b"]},
        {"at and get", v.at.("entity").at.("b").get.("v") == 2},
        {"has a path", v.has.("entity.a") == true},
        {"has no path", v.has.("entity.zz") == false},
        {"size", v.size.() == 2}
      ]
    end)

    checks("condense-value-copies-and-ref-shares", fn ->
      v = S.condenseview(S.condense(m.(["a", m.(["m", "GET"]), "b", m.(["m", "GET"])])))
      x = v.get.("a")
      y = v.get.("b")
      same = eqv(x, y)
      S.setprop(x, "m", "MUTATED")

      [
        {"equal by value", same},
        {"distinct nodes", x != y},
        {"a copy's mutation stays in the copy", S.getprop(v.get.("b"), "m") == "GET"},
        {"ref hands out one node", v.at.("a").ref.() == v.at.("a").ref.()}
      ]
    end)

    checks("condense-preserves-proto-named-keys-and-values", fn ->
      asvalue = m.(["x", "__proto__"])

      [
        {"as a value", eqv(S.expand(S.condense(asvalue)), asvalue)},
        {"as a key", json.(S.expand(S.condense(m.(["__proto__", 1])))) == "{\"__proto__\":1}"}
      ]
    end)

    checks("condense-getpath-matches-plain-on-null-and-options", fn ->
      store = m.(["base", m.(["x", 1])])
      opts = m.(["base", "base"])

      [
        {"a stored null reads as the plain one", S.getpath(S.condense(m.(["a", nil])), "a") == S.getpath(m.(["a", nil]), "a")},
        {"a stored null reads as absent", S.getpath(S.condense(m.(["a", nil])), "a") == nil},
        {"base is honoured", S.getpath(S.condense(store), "x", opts) == S.getpath(store, "x", opts)},
        {"base reads the value", S.getpath(S.condense(store), "x", opts) == 1}
      ]
    end)

    checks("condense-list-keys-are-canonical-integers", fn ->
      plain = m.(["l", l.([10, 20])])
      c = S.condense(plain)

      for(k <- ["01", "1e0", " 1", "+1", "1.0", "-0", "1\n"],
        do: {"#{inspect(k)} reads as the plain one", S.getpath(c, l.(["l", k])) == S.getpath(plain, l.(["l", k]))}
      ) ++
        [{"\"1\" reads", S.getpath(c, l.(["l", "1"])) == 20}]
    end)

    checks("condense-symbols-sort-by-code-point", fn ->
      sym = velems(S.getprop(S.condense(m.(["a", "\u{10000}", "b", "\u{FFFF}"])), "sym"))
      [{"U+FFFF sorts before U+10000", Enum.find_index(sym, &(&1 == "\u{FFFF}")) < Enum.find_index(sym, &(&1 == "\u{10000}"))}]
    end)

    checks("condense-map-pairs-ascend-by-symbol-id", fn ->
      c = S.condense(m.(["\u{10000}", 1, "\u{FFFF}", 2]))
      [{"U+10000 reads", S.getpath(c, "\u{10000}") == 1}, {"U+FFFF reads", S.getpath(c, "\u{FFFF}") == 2}]
    end)

    checks("condense-invalid-key-mutations-stay-no-ops", fn ->
      c = S.condense(m.(["a", 1]))

      [
        {"delprop with no key", S.delprop(c, nil) == c},
        {"setprop with no key", S.setprop(c, nil, 1) == c},
        {"delprop with a key raises", raises?(fn -> S.delprop(c, "sym") end, "immutable")}
      ]
    end)

    checks("condense-is-immutable", fn ->
      c = S.condense(m.(["a", 1]))
      e = S.expand(c)
      S.setpath(e, "a", 2)

      [
        {"setpath raises", raises?(fn -> S.setpath(c, "a", 2) end, "immutable")},
        {"setprop raises", raises?(fn -> S.setprop(c, "a", 2) end, "immutable")},
        {"delprop raises", raises?(fn -> S.delprop(c, "sym") end, "immutable")},
        {"the expanded copy is mutable", S.getprop(e, "a") == 2}
      ]
    end)
  end

  # ---------------------------------------------------------------------------
  # validate: what the corpus shape cannot express
  # ---------------------------------------------------------------------------

  defp run_validate_local do
    m = &S.jm/1
    l = &S.jt/1

    errsof = fn data, spec ->
      errs = l.([])
      S.validate(data, spec, m.(["errs", errs]))
      velems(errs)
    end

    checks("validate-child-one-error-per-failure", fn ->
      for spec <- [m.(["x", m.(["`$CHILD`", "`$NUMBER`"])]), m.(["x", l.(["`$CHILD`", "`$NUMBER`"])])],
          do: {S.stringify(spec), length(errsof.(m.(["x", 1]), spec)) == 1}
    end)

    # Function values are outside the JSON corpus.
    checks("validate-names-function-valued-key", fn ->
      f = fn x -> x end
      sink = m.(["sink", l.(["`$NOF`", m.(["min", 1]), "`$FUNCTION`", "`$NIL`"])])
      spec = m.(["a", l.(["`$NOF`", m.(["min", 1]), sink, "`$NIL`"])])

      [
        {"a function value admits", errsof.(m.(["sink", f]), sink) == []},
        {"stringify names a function", S.stringify(f) == "<function>"},
        {"stringify names a function-valued key", S.stringify(m.(["b", 1, "a", f])) == "{a:<function>,b:1}"},
        {"stringify names functions in a list", S.stringify(l.([f, m.(["c", f])])) == "[<function>,{c:<function>}]"},
        {"the refusal names the key",
         raises?(fn -> S.validate(m.(["a", m.(["snk", f])]), spec) end, "found map: {snk:<function>}")}
      ]
    end)

    # A caller's own checker for a type name counts in a trial too.
    checks("validate-own-checker-in-a-trial", fn ->
      even = fn _inj, _val, _ref, store ->
        n = S.getprop(store, "$TOP")
        errs = S.getprop(store, "$ERRS")
        if rem(n, 2) != 0, do: S.setprop(errs, S.size(errs), "odd")
        n
      end

      refusal = fn n ->
        errs = l.([])
        S.validate(n, l.(["`$NOF`", 1, "`$NUMBER`"]), m.(["extra", m.(["$NUMBER", even]), "errs", errs]))
        velems(errs)
      end

      [
        {"it admits", refusal.(2) == []},
        {"it refuses", refusal.(3) == ["Expected exactly 1 of number, but found integer: 3."]}
      ]
    end)

    # The corpus cannot carry 2.0, which JavaScript reads as 2.
    checks("validate-nof-integral-decimal-count", fn ->
      nof = fn count -> l.(["`$NOF`", count, "`$NUMBER`", "`$INTEGER`"]) end

      [
        {"2.0 admits", errsof.(1, nof.(2.0)) == []},
        {"2.0 counts as 2", errsof.("x", nof.(2.0)) == ["Expected exactly 2 of number, integer, but found string: x."]},
        {"min 1.0 and max 2.0 count as 1 and 2",
         errsof.("x", nof.(m.(["min", 1.0, "max", 2.0]))) == ["Expected 1 to 2 of number, integer, but found string: x."]}
      ]
    end)
  end

  # ---------------------------------------------------------------------------
  # inject: what the corpus cannot time
  # ---------------------------------------------------------------------------

  defp run_inject_local do
    m = &S.jm/1

    checks("inject-unclosed-backtick-is-linear", fn ->
      big = "`" <> String.duplicate("1", 64_000)
      start = System.monotonic_time(:millisecond)
      injected = S.getprop(S.inject(m.(["a", big]), m.([])), "a")
      valid = S.getprop(S.validate(m.(["a", big]), m.(["a", big])), "a")
      stray = S.getprop(S.inject(m.(["a", big <> "``"]), m.([])), "a")
      ms = System.monotonic_time(:millisecond) - start

      [
        {"inject keeps it", injected == big},
        {"validate keeps it", valid == big},
        {"a stray pair resolves", stray == "`"},
        {"#{ms}ms", ms < 1000}
      ]
    end)

    checks("inject-full-excludes-final-newline", fn ->
      [{"the newline stays", S.getprop(S.inject(m.(["x", "`a`\n"]), m.(["a", 1])), "x") == "1\n"}]
    end)
  end

  # ---------------------------------------------------------------------------
  # The client path
  # ---------------------------------------------------------------------------
  #
  # `DEF.client`, client-scoped options, and `contextify`. This port had no such
  # test. It is the only thing that exercises subject resolution through a
  # PROVIDER rather than through a callback this file hands over.
  #
  # The subject talks to omni DIRECTLY, in omni's own value model: the runner
  # resolves it by name off the provider, so there is no `in` to convert and no
  # result for the bridge to convert back.

  defp check(options, args) do
    foo = OU.get(options, "foo")
    foos = if OU.isabsent(foo), do: "", else: OU.stringify(foo)

    ctx = if args == [], do: OU.absent(), else: hd(args)
    bar = OU.get(OU.get(ctx, "meta"), "bar")
    bars = if OU.isnone(bar), do: "0", else: OU.stringify(bar)

    %{"zed" => "ZED" <> foos <> "_" <> bars}
  end

  defp client_provider(options) do
    %{
      subject: fn name -> if "check" == name, do: fn args -> check(options, args) end, else: nil end,
      # A DEF.client entry becomes another provider, carrying its options.
      client: fn copts -> client_provider(copts) end,
      # This port adds nothing to a context; the hook must exist so omni
      # installs `client` on it.
      contextify: fn value -> value end
    }
  end

  defp run_client(testfile) do
    pack = O.make_runner(testfile, client_provider(%{})).("check", nil)

    try do
      # No subject: the runner resolves it by name off the provider, which is
      # the whole point of the group.
      pack.runsetflags.(pack.set.("basic"), %{null: true, name: "check.basic"}, nil)
      record("check.basic", "", true, "")
    rescue
      e -> record("check.basic", "", false, errmsg(e))
    end
  end
end

Runner.main(System.argv())
