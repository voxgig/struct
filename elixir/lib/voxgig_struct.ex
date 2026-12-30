# Copyright (c) 2025-2026 Voxgig Ltd. MIT LICENSE.
#
# Voxgig Struct — Elixir port.
#
# A faithful port of the canonical TypeScript implementation
# (typescript/src/StructUtility.ts). The canonical algorithm mutates nodes in
# place and relies on reference-stable nodes (shared references seen by walk /
# merge / inject). The BEAM has no mutable, reference-stable native collection,
# so this port emulates a small mutable heap with ETS (an OTP-stdlib facility,
# like the JVM heap the Clojure port uses or Rust's Rc<RefCell>): a node is a
# tagged reference `{:vmap, id}` / `{:vlist, id}` whose contents live in the
# heap table and are replaced on mutation; the reference is stable, so all
# holders observe updates.
#
# Like the Python / Clojure / Dart ports, Elixir has a single `nil`, so the
# canonical `undefined` and JSON `null` are both `nil`; the Group A/B rules
# recover the distinction, and a NOARG sentinel marks "no argument supplied".
#
# Zero third-party runtime dependencies (ETS and :re/Regex are OTP stdlib).

defmodule Voxgig.Struct do
  @moduledoc "Faithful Elixir port of voxgig/struct. See AGENTS.md."

  # ---------------------------------------------------------------------------
  # Mutable heap (ETS)
  # ---------------------------------------------------------------------------

  @heap :vox_struct_heap
  @heap_owner :vox_struct_heap_owner
  @index :vox_struct_scope_index
  @scope_key :vox_struct_scope
  @open_key {__MODULE__, :open_scopes}

  # A named ETS table is owned by the process that created it and dies with
  # that process. The values here are HANDLES into it - {:vmap, id} - and they
  # are passed across process boundaries freely: ExUnit runs every test in its
  # own process, and a generated SDK caches its config in :persistent_term,
  # which outlives all of them. So the table has to outlive its creator, or a
  # handle that is still very much alive resolves into a fresh empty table.
  #
  # Adding ensure_heap to hget stopped that raising ArgumentError, but a silent
  # nil turned out to be worse than the raise: the generated config's staleness
  # check (`usable?`) was written to read the raise as "rebuild me", so once the
  # raise stopped, a dead handle was cached as good and clone/1 crashed further
  # down with "Enumerable not implemented for nil of type Atom" - nothing in the
  # message pointing at the heap.
  #
  # The table is therefore owned by a dedicated process that never exits, and
  # every id stays valid for the life of the VM.
  defp ensure_heap do
    case :ets.whereis(@index) do
      :undefined -> start_heap()
      _ -> :ok
    end
  end

  defp start_heap do
    caller = self()

    spawn(fn ->
      owner =
        try do
          Process.register(self(), @heap_owner)
          true
        rescue
          ArgumentError -> false
        end

      if owner do
        if :ets.whereis(@heap) == :undefined,
          do: :ets.new(@heap, [:set, :public, :named_table])

        if :persistent_term.get(@open_key, nil) == nil,
          do: :persistent_term.put(@open_key, :counters.new(1, [:atomics]))

        if :ets.whereis(@index) == :undefined,
          do: :ets.new(@index, [:ordered_set, :public, :named_table])
      end

      send(caller, :vox_heap_ready)

      # Hold the tables for the life of the VM. This process does nothing else.
      if owner, do: Process.sleep(:infinity)
    end)

    receive do
      :vox_heap_ready -> :ok
    after
      5_000 -> :ok
    end

    await_heap(1_000)
  end

  # The loser of a registration race reports ready before the winner has
  # necessarily created the tables, so wait on the last one it creates.
  defp await_heap(0), do: :ok

  defp await_heap(n) do
    case :ets.whereis(@index) do
      :undefined ->
        Process.sleep(1)
        await_heap(n - 1)

      _ ->
        :ok
    end
  end

  # A row is {id, contents, owner, stamp}: owner is the ref of the scope that
  # frees it, or nil for a row kept for good, and each write gives a new stamp.
  # The index lists each scope's rows as {{ref, id}}, written before the row, so
  # a process killed between the two leaves an entry with no row rather than a
  # row no scope will free.
  defp alloc(contents) do
    ensure_heap()
    id = :erlang.unique_integer([:positive, :monotonic])

    case Process.get(@scope_key) do
      [ref | _] = stack ->
        :ets.insert(@index, {{ref, id}})
        :ets.insert(@heap, {id, contents, ref, nil})
        reown(contents, ref, stack)

      _ ->
        :ets.insert(@heap, {id, contents, nil, nil})

        if :counters.get(:persistent_term.get(@open_key), 1) > 0,
          do: reown(contents, nil, [])
    end

    id
  end

  # ensure_heap here too, not only in alloc, so a read can never hit a missing
  # table. With a permanent owner (above) that should not arise; before there
  # was one, it raised ArgumentError from whichever unrelated test happened to
  # run second.
  defp hget(id) do
    ensure_heap()

    case :ets.lookup(@heap, id) do
      [{_, c, _, _}] -> c
      _ -> nil
    end
  end

  # A process with no scope open skips the ownership check, here and in
  # alloc, while no process anywhere has one open: the whole cost to a program
  # that uses none.
  # `added` is what the write puts in that the row did not hold before: the
  # rest already obeys the row's owner, so only it is checked.
  defp hset(id, contents, added) do
    ensure_heap()

    case Process.get(@scope_key) do
      [_ | _] = stack ->
        write(id, contents, added, stack)

      _ ->
        if :counters.get(:persistent_term.get(@open_key), 1) > 0 do
          write(id, contents, added, [])
        else
          # With no scope open anywhere, every row is kept for good.
          :ets.insert(@heap, {id, contents, nil, :erlang.unique_integer()})
        end
    end
  end

  # Read without the contents, which a read of the whole row would copy.
  defp stamp(id) do
    :ets.lookup_element(@heap, id, 4)
  rescue
    ArgumentError -> nil
  end

  # A write to a freed row keeps what it writes rather than losing it.
  defp hput(id, contents) do
    stamp = :erlang.unique_integer()

    :ets.update_element(@heap, id, [{2, contents}, {4, stamp}]) or
      :ets.insert(@heap, {id, contents, nil, stamp})
  end

  # ---------------------------------------------------------------------------
  # Scope: frees the heap rows a block allocates and nothing reaches
  # ---------------------------------------------------------------------------

  # A scope owns the rows allocated while it is innermost, and a row refers
  # only to rows of its own owner, of a scope enclosing it, or kept for good.
  # A write that would break that moves the rows it reaches to the written
  # row's owner first. At the end, the rows the result reaches pass to the
  # enclosing scope, ids unchanged, and the rest are deleted.
  def scope(fun) when is_function(fun, 0) do
    ensure_heap()
    ref = make_ref()
    outer = Process.get(@scope_key, [])
    open = :persistent_term.get(@open_key)
    Process.put(@scope_key, [ref | outer])
    :counters.add(open, 1, 1)

    try do
      fun.()
    catch
      kind, reason ->
        stacktrace = __STACKTRACE__
        scope_end(ref, outer, {reason, stacktrace})
        :erlang.raise(kind, reason, stacktrace)
    else
      result ->
        scope_end(ref, outer, result)
        result
    after
      Process.put(@scope_key, outer)
      :counters.sub(open, 1, 1)
    end
  end

  # The scopes open in this process, for a helper process to join.
  def scope_token, do: {:vox_scope, Process.get(@scope_key, [])}

  # Runs fun with the scopes of the process that made the token: what it
  # allocates belongs to that process's innermost scope, which frees it. The
  # helper must have finished, or been killed, before that scope ends.
  def scope_join({:vox_scope, stack}, fun) when is_function(fun, 0) do
    ensure_heap()
    saved = Process.get(@scope_key)
    Process.put(@scope_key, stack)

    try do
      fun.()
    after
      if saved == nil, do: Process.delete(@scope_key), else: Process.put(@scope_key, saved)
    end
  end

  # Every row the value reaches is kept for the life of the VM. For a handle
  # held outside the heap: a process dictionary, an Agent, another table.
  def keep(value) do
    ensure_heap()
    reown(value, nil, [])
    value
  end

  defp scope_end(ref, outer, value) do
    reown_from(value, ref, List.first(outer))

    for {{_, id}} <- :ets.match_object(@index, {{ref, :_}}) do
      :ets.select_delete(@heap, [{{id, :_, ref, :_}, [], [true]}])
    end

    :ets.match_delete(@index, {{ref, :_}})
  end

  # A walk in another process that changes the row's owner meanwhile has read
  # the contents before this write, so what the write added moves again.
  defp write(id, contents, added, stack) do
    target = written_owner(id)
    reown(added, target, stack)
    hput(id, contents)
    follow(id, added, stack, target)
  end

  defp follow(id, added, stack, target) do
    case written_owner(id) do
      ^target ->
        :ok

      now ->
        reown(added, now, stack)
        follow(id, added, stack, now)
    end
  end

  # hput brings a freed row back kept for good.
  defp written_owner(id) do
    case owner(id) do
      {:ok, target} -> target
      :none -> nil
    end
  end

  defp owner(id) do
    {:ok, :ets.lookup_element(@heap, id, 3)}
  rescue
    ArgumentError -> :none
  end

  # Moves every row the value reaches whose owner may end before `target` to
  # `target`, or keeps it for good where the two owners cannot be ordered.
  # A row moves after the rows it refers to, so a helper killed part way
  # leaves no moved row over a row its scope still owns, outside a cycle.
  # `seen` holds each row with the owner it moves to, which ends a walk round
  # a cycle.
  defp reown(value, target, stack) do
    reown(value, target, stack, MapSet.new())
    :ok
  end

  defp reown({tag, id}, target, stack, seen)
       when tag in [:vmap, :vlist, :vinj] and is_integer(id) do
    case decide(id, target, stack) do
      {:move, owner, new} ->
        if MapSet.member?(seen, {id, new}),
          do: seen,
          else: move(id, owner, new, target, stack, seen)

      :stay ->
        seen
    end
  end

  defp reown([h | t], target, stack, seen),
    do: reown(t, target, stack, reown(h, target, stack, seen))

  defp reown(tuple, target, stack, seen) when is_tuple(tuple),
    do: reown(Tuple.to_list(tuple), target, stack, seen)

  defp reown(value, target, stack, seen) when is_map(value) or is_function(value),
    do: reown(terms(value), target, stack, seen)

  defp reown(_other, _target, _stack, seen), do: seen

  defp decide(id, target, stack) do
    with {:ok, owner} <- owner(id),
         false <- outlives(owner, target, stack) do
      {:move, owner, if(owner in stack and target in stack, do: target, else: nil)}
    else
      _ -> :stay
    end
  end

  # The row moves only while it holds what was walked, under the owner
  # decided: a row another process changed meanwhile is decided and walked
  # again, so writes without pause hold the move up until they pause.
  defp move(id, owner, new, target, stack, seen) do
    contents = hget(id)
    seen = reown(contents, new, stack, MapSet.put(seen, {id, new}))

    if swap_held(id, contents, owner, new) do
      seen
    else
      case decide(id, target, stack) do
        {:move, now, again} -> move(id, now, again, target, stack, seen)
        :stay -> seen
      end
    end
  end

  defp outlives(nil, _target, _stack), do: true
  defp outlives(owner, owner, _stack), do: true
  defp outlives(_owner, nil, _stack), do: false

  defp outlives(owner, target, stack) do
    case Enum.find(stack, &(&1 == owner or &1 == target)) do
      ^target -> owner in stack
      _ -> false
    end
  end

  # Passes the rows `from` owns that the value reaches to `to`.
  defp reown_from({tag, id}, from, to) when tag in [:vmap, :vlist, :vinj] and is_integer(id) do
    case owner(id) do
      {:ok, ^from} -> if swap_owner(id, from, to), do: reown_from(hget(id), from, to), else: :ok
      _ -> :ok
    end
  end

  defp reown_from([h | t], from, to) do
    reown_from(h, from, to)
    reown_from(t, from, to)
  end

  defp reown_from(tuple, from, to) when is_tuple(tuple),
    do: reown_from(Tuple.to_list(tuple), from, to)

  defp reown_from(value, from, to) when is_map(value) or is_function(value),
    do: reown_from(terms(value), from, to)

  defp reown_from(_other, _from, _to), do: :ok

  # Changes the row's owner only if it is still `old`, and with `contents`
  # only while the row holds them. An index entry left by a failed swap is
  # dropped with its scope, which deletes only rows it owns.
  defp swap_owner(id, old, new), do: swap(id, old, new, [])

  defp swap_held(id, contents, old, new),
    do: swap(id, old, new, [{:"=:=", :"$1", {:const, contents}}])

  defp swap(id, old, new, guard) do
    if new != nil, do: :ets.insert(@index, {{new, id}})

    swapped =
      1 ==
        :ets.select_replace(@heap, [
          {{id, :"$1", old, :"$2"}, guard, [{{id, :"$1", {:const, new}, :"$2"}}]}
        ])

    if swapped and old != nil, do: :ets.delete(@index, {old, id})
    swapped
  end

  # The values inside a map, a struct included, or a function's captured
  # environment.
  defp terms(map) when is_map(map), do: Map.to_list(map)

  defp terms(fun) do
    {:env, env} = :erlang.fun_info(fun, :env)
    env
  end

  defp vmap_new(pairs), do: {:vmap, alloc(pairs)}
  defp vlist_new(items), do: {:vlist, alloc(items)}
  defp empty_map, do: vmap_new([])
  defp empty_list, do: vlist_new([])

  defp map_pairs({:vmap, id}), do: hget(id)
  defp map_set_pairs({:vmap, id}, pairs, added), do: hset(id, pairs, added)
  defp list_items({:vlist, id}), do: hget(id)
  defp list_set_items({:vlist, id}, items, added), do: hset(id, items, added)

  # Injection cell
  defp vinj_new(fields), do: {:vinj, alloc(fields)}
  defp ig({:vinj, id}, k), do: Map.get(hget(id), k)

  defp is_({:vinj, id}, k, v) do
    hset(id, Map.put(hget(id), k, v), v)
    v
  end

  defp isinj({:vinj, _}), do: true
  defp isinj(_), do: false

  # ---------------------------------------------------------------------------
  # Sentinels / constants
  # ---------------------------------------------------------------------------

  @noarg :vox_noarg
  def noarg, do: @noarg

  @skip :vox_skip
  @delete :vox_delete
  @heldnull :vox_heldnull
  def skip, do: @skip
  def delete, do: @delete
  def is_skip(v), do: v == @skip
  def is_delete(v), do: v == @delete

  @m_keypre "key:pre"
  @m_keypost "key:post"
  @m_val "val"
  def m_keypre, do: 1
  def m_keypost, do: 2
  def m_val, do: 4

  defp mode_to_num(@m_keypre), do: 1
  defp mode_to_num(@m_keypost), do: 2
  defp mode_to_num(@m_val), do: 4
  defp mode_to_num(_), do: 0

  @s_dkey "$KEY"
  @s_banno "`$ANNO`"
  @s_dtop "$TOP"
  @s_derrs "$ERRS"
  @s_dspec "$SPEC"
  @s_bexact "`$EXACT`"
  @s_bval "`$VAL`"
  @s_bkey "`$KEY`"
  @s_bopen "`$OPEN`"
  @s_mt ""
  @s_bt "`"
  @s_ds "$"
  @s_cn ":"
  @s_key "KEY"
  @s_viz ": "
  @s_funcviz "<function>"

  @t_any 0x7FFFFFFF
  @t_noval 0x40000000
  @t_boolean 0x20000000
  @t_decimal 0x10000000
  @t_integer 0x08000000
  @t_number 0x04000000
  @t_string 0x02000000
  @t_function 0x01000000
  @t_null 0x00400000
  @t_list 0x00004000
  @t_map 0x00002000
  @t_instance 0x00001000
  @t_scalar 0x00000080
  @t_node 0x00000040

  def t_any, do: @t_any
  def t_noval, do: @t_noval
  def t_boolean, do: @t_boolean
  def t_decimal, do: @t_decimal
  def t_integer, do: @t_integer
  def t_number, do: @t_number
  def t_string, do: @t_string
  def t_function, do: @t_function
  def t_null, do: @t_null
  def t_list, do: @t_list
  def t_map, do: @t_map
  def t_instance, do: @t_instance
  def t_scalar, do: @t_scalar
  def t_node, do: @t_node

  @typename {
    "any", "nil", "boolean", "decimal", "integer", "number", "string", "function",
    "symbol", "null", "", "", "", "", "", "", "", "list", "map", "instance",
    "", "", "", "", "scalar", "node"
  }

  @maxdepth 32

  @r_inject_full ~r/^`(\$[A-Z]+|[^`]*)[0-9]*`$/
  @r_inject_part ~r/`([^`]*)`/
  @r_meta_path ~r/^([^$]+)\$([=~])(.+)$/
  @r_transform_name ~r/`\$([A-Z]+)`/
  @r_checker_name ~r/^\$[A-Z]+$/
  @r_command_full ~r/^`\$[A-Z]+[0-9]*`\z/
  # \z, not $: PCRE's $ also matches before a trailing newline.
  @r_list_key ~r/^(0|-?[1-9][0-9]*)\z/
  @r_decimal ~r/^(?<sign>[+-]?)(?=\.?[0-9])(?<whole>[0-9]*)(?:\.(?<part>[0-9]*))?(?:[eE](?<power>[+-]?[0-9]+))?\z/
  @r_radix ~r/^0(?:[xX][0-9a-fA-F]+|[oO][0-7]+|[bB][01]+)\z/

  # The BEAM has no infinity: an integer past every float stands in for it.
  @infinity Bitwise.bsl(1, 1024)

  @condense_version 1
  @condense_map 0
  @condense_list 1
  @condense_str 2
  @condense_num 3
  @condense_true 4
  @condense_false 5
  @condense_null 6
  @s_condense "$condense"
  @s_condsym "sym"
  @s_condnode "node"
  @s_condroot "root"
  @condense_immutable "struct: condensed structures are immutable - expand() first, then modify the copy"

  # ---------------------------------------------------------------------------
  # Low-level helpers
  # ---------------------------------------------------------------------------

  defp is_intish(n) when is_integer(n), do: true
  defp is_intish(n) when is_float(n), do: n == Float.floor(n)
  defp is_intish(_), do: false

  defp num_to_string(n) when is_integer(n), do: Integer.to_string(n)

  defp num_to_string(n) when is_float(n) do
    cond do
      n == Float.floor(n) and abs(n) < 1.0e16 -> Integer.to_string(trunc(n))
      true -> shortest_float(n)
    end
  end

  # Erlang's shortest digits, laid out as JavaScript lays them out.
  defp shortest_float(n) do
    {mant, exp} =
      case String.split(:erlang.float_to_binary(abs(n), [:short]), "e") do
        [mant, exp] -> {mant, String.to_integer(exp)}
        [mant] -> {mant, 0}
      end

    [whole, frac] = String.split(mant, ".")
    trimmed = String.trim_leading(whole <> frac, "0")
    digits = String.trim_trailing(trimmed, "0")
    size = byte_size(digits)
    point = exp + byte_size(trimmed) - byte_size(frac)
    sign = if n < 0, do: "-", else: ""

    sign <>
      cond do
        size <= point and point <= 21 ->
          digits <> String.duplicate("0", point - size)

        0 < point and point <= 21 ->
          binary_part(digits, 0, point) <> "." <> binary_part(digits, point, size - point)

        -6 < point and point <= 0 ->
          "0." <> String.duplicate("0", -point) <> digits

        true ->
          <<first::binary-size(1), rest::binary>> = digits
          expsign = if point < 1, do: "e-", else: "e+"
          first <> if(rest == "", do: "", else: "." <> rest) <> expsign <> Integer.to_string(abs(point - 1))
      end
  end

  defp js_string(nil), do: "null"
  defp js_string(true), do: "true"
  defp js_string(false), do: "false"
  defp js_string(v) when is_number(v), do: num_to_string(v)
  defp js_string(v) when is_binary(v), do: v
  defp js_string(v) when is_function(v), do: "function"
  defp js_string(@skip), do: "skip"
  defp js_string(@delete), do: "delete"

  defp js_string({:vlist, _} = v) do
    list_items(v)
    |> Enum.map(fn x -> if x == nil, do: "", else: js_string(x) end)
    |> Enum.join(",")
  end

  defp js_string({:vmap, _}), do: "[object Object]"
  defp js_string(v), do: inspect(v)

  defp mapkey(k) when is_binary(k), do: k
  defp mapkey(k) when is_number(k), do: num_to_string(k)
  defp mapkey(k), do: js_string(k)

  # A list key's index, possibly negative: an integral number, or the string an
  # integer prints as. "01", "+1", " 1", "1.0", "-0" and 1.5 are not list keys.
  defp listidx_(k) when is_integer(k), do: k
  defp listidx_(k) when is_float(k), do: if(is_intish(k), do: trunc(k), else: nil)
  defp listidx_(k) when is_binary(k), do: if(Regex.match?(@r_list_key, k), do: String.to_integer(k), else: nil)
  defp listidx_(_), do: nil

  defp clz32(n0) do
    n = Bitwise.band(n0, 0xFFFFFFFF)

    if n == 0 do
      32
    else
      clz_loop(n, 0)
    end
  end

  defp clz_loop(n, r) do
    if Bitwise.band(n, 0x80000000) != 0 do
      r
    else
      clz_loop(Bitwise.band(Bitwise.bsl(n, 1), 0xFFFFFFFF), r + 1)
    end
  end

  # ---------------------------------------------------------------------------
  # Minor utilities
  # ---------------------------------------------------------------------------

  def isnode({:vmap, _}), do: true
  def isnode({:vlist, _}), do: true
  def isnode(_), do: false

  def ismap({:vmap, _}), do: true
  def ismap(_), do: false

  def islist({:vlist, _}), do: true
  def islist(_), do: false

  def isfunc(v), do: is_function(v)

  def iskey(k) when is_binary(k), do: k != ""
  def iskey(k) when is_boolean(k), do: false
  def iskey(k) when is_number(k), do: true
  def iskey(_), do: false

  def isempty(v \\ nil) do
    cond do
      v == nil -> true
      v == "" -> true
      islist(v) -> list_items(v) == []
      ismap(v) -> map_pairs(v) == []
      true -> false
    end
  end

  def getdef(v, alt), do: if(v == nil, do: alt, else: v)

  def typify(value \\ @noarg) do
    cond do
      value == @noarg -> @t_noval
      value == nil -> Bitwise.bor(@t_scalar, @t_null)
      is_boolean(value) -> Bitwise.bor(@t_scalar, @t_boolean)
      is_integer(value) -> Bitwise.bor(Bitwise.bor(@t_scalar, @t_number), @t_integer)
      is_float(value) -> typify_float(value)
      is_binary(value) -> Bitwise.bor(@t_scalar, @t_string)
      is_function(value) -> Bitwise.bor(@t_scalar, @t_function)
      islist(value) -> Bitwise.bor(@t_node, @t_list)
      ismap(value) -> Bitwise.bor(@t_node, @t_map)
      true -> Bitwise.bor(@t_node, @t_instance)
    end
  end

  defp typify_float(value) do
    cond do
      value != value -> @t_noval
      value == Float.floor(value) -> Bitwise.bor(Bitwise.bor(@t_scalar, @t_number), @t_integer)
      true -> Bitwise.bor(Bitwise.bor(@t_scalar, @t_number), @t_decimal)
    end
  end

  def typename(t \\ 0) do
    i = clz32(t)
    if i >= 0 and i < tuple_size(@typename), do: elem(@typename, i), else: elem(@typename, 0)
  end

  def size(v \\ nil) do
    cond do
      islist(v) -> length(list_items(v))
      ismap(v) -> length(map_pairs(v))
      is_binary(v) -> String.length(v)
      is_boolean(v) -> if v, do: 1, else: 0
      is_integer(v) -> v
      is_float(v) -> trunc(Float.floor(v))
      true -> 0
    end
  end

  def strkey(key \\ nil) do
    cond do
      key == nil -> @s_mt
      is_binary(key) -> key
      is_boolean(key) -> @s_mt
      is_number(key) -> if(is_intish(key), do: num_to_string(key), else: num_to_string(Float.floor(key)))
      true -> @s_mt
    end
  end

  def keysof(v \\ nil) do
    cond do
      ismap(v) -> map_pairs(v) |> Enum.map(&elem(&1, 0)) |> Enum.sort()
      islist(v) -> n = length(list_items(v)); if(n == 0, do: [], else: Enum.map(0..(n - 1), &Integer.to_string/1))
      true -> []
    end
  end

  defp omap_get(pairs, k) do
    case List.keyfind(pairs, k, 0) do
      {_, v} -> {:ok, v}
      nil -> :error
    end
  end

  defp omap_put(pairs, k, v) do
    if List.keymember?(pairs, k, 0) do
      Enum.map(pairs, fn {kk, vv} -> if kk == k, do: {k, v}, else: {kk, vv} end)
    else
      pairs ++ [{k, v}]
    end
  end

  defp omap_del(pairs, k), do: Enum.reject(pairs, fn {kk, _} -> kk == k end)

  # The value a node stores at key, or :error. A list reads only a non-negative
  # list key, a map only a string or number key.
  defp readprop_(val, key) do
    cond do
      islist(val) ->
        case listidx_(key) do
          ki when is_integer(ki) and ki >= 0 ->
            items = list_items(val)
            if ki < length(items), do: {:ok, Enum.at(items, ki)}, else: :error

          _ ->
            :error
        end

      ismap(val) and (is_binary(key) or is_number(key)) ->
        omap_get(map_pairs(val), mapkey(key))

      true ->
        :error
    end
  end

  def getprop(val, key, alt \\ nil) do
    if val == nil or key == nil do
      alt
    else
      out = lookup_(val, key)
      if out == nil or out == @noarg, do: alt, else: out
    end
  end

  defp lookup_(val, key) do
    case readprop_(val, key) do
      {:ok, v} -> v
      :error -> nil
    end
  end

  # Literal presence, beside lookup_: a nil the node holds is a null, not an absent key.
  defp holds_(node, key), do: readprop_(node, key) != :error

  def haskey(val \\ nil, key \\ nil), do: getprop(val, key) != nil

  def getelem(val, key, alt \\ nil) do
    if val == nil or key == nil do
      alt
    else
      out =
        case if(islist(val), do: listidx_(key), else: nil) do
          nil ->
            nil

          ki ->
            items = list_items(val)
            # A negative key counts from the end.
            nk = if ki < 0, do: length(items) + ki, else: ki
            if nk >= 0, do: Enum.at(items, nk), else: nil
        end

      if out == nil do
        if isfunc(alt), do: alt.(), else: alt
      else
        out
      end
    end
  end

  defp getprop_raw(v, k) do
    cond do
      ismap(v) ->
        case omap_get(map_pairs(v), k) do
          {:ok, x} -> x
          :error -> nil
        end

      islist(v) ->
        i = String.to_integer(k)
        items = list_items(v)
        if i >= 0 and i < length(items), do: Enum.at(items, i), else: nil

      true ->
        nil
    end
  end

  defp items_pairs(v) do
    cond do
      ismap(v) -> List.keysort(map_pairs(v), 0)
      islist(v) -> Enum.with_index(list_items(v), fn x, i -> {Integer.to_string(i), x} end)
      true -> []
    end
  end

  # The elements of a list as an Elixir list, in one read of the node: a loop
  # of getelem reads all of it for each element.
  def elements(v), do: if(islist(v), do: list_items(v), else: [])

  def items(v \\ nil) do
    vlist_new(Enum.map(items_pairs(v), fn {k, x} -> vlist_new([k, x]) end))
  end

  defp items_v(v, f), do: vlist_new(Enum.map(items_pairs(v), f))

  def flatten(l, depth \\ 1) do
    if not islist(l) do
      l
    else
      vlist_new(
        Enum.flat_map(list_items(l), fn item ->
          if islist(item) and depth > 0, do: list_items(flatten(item, depth - 1)), else: [item]
        end)
      )
    end
  end

  def filter(val, check) do
    vlist_new(for {k, x} <- items_pairs(val), check.({k, x}), do: x)
  end

  def setprop(parent, key, val) do
    cond do
      not iskey(key) ->
        parent

      ismap(parent) ->
        pairs = map_pairs(parent)
        if condensedpairs_(pairs), do: raise(Voxgig.Struct.Error, message: @condense_immutable)
        map_set_pairs(parent, omap_put(pairs, mapkey(key), val), val)
        parent

      islist(parent) ->
        case listidx_(key) do
          nil ->
            parent

          ki ->
            items = list_items(parent)
            len = length(items)

            new =
              cond do
                ki >= 0 ->
                  ki2 = if ki > len, do: len, else: ki
                  if ki2 >= len, do: items ++ [val], else: List.replace_at(items, ki2, val)

                true ->
                  [val | items]
              end

            list_set_items(parent, new, val)
            parent
        end

      true ->
        parent
    end
  end

  def delprop(parent, key) do
    cond do
      not iskey(key) ->
        parent

      ismap(parent) ->
        pairs = map_pairs(parent)
        if condensedpairs_(pairs), do: raise(Voxgig.Struct.Error, message: @condense_immutable)
        map_set_pairs(parent, omap_del(pairs, mapkey(key)), [])
        parent

      islist(parent) ->
        case listidx_(key) do
          nil ->
            parent

          ki ->
            items = list_items(parent)
            if ki >= 0 and ki < length(items), do: list_set_items(parent, List.delete_at(items, ki), [])
            parent
        end

      true ->
        parent
    end
  end

  def clone(v \\ nil) do
    cond do
      ismap(v) -> vmap_new(Enum.map(map_pairs(v), fn {k, x} -> {k, clone(x)} end))
      islist(v) -> vlist_new(Enum.map(list_items(v), &clone/1))
      true -> v
    end
  end

  def slice(val, start \\ nil, stop \\ nil, mutate \\ false) do
    cond do
      is_number(val) and not is_boolean(val) ->
        low = if is_number(start) and val < start, do: start, else: val
        if is_number(stop) and low > stop - 1, do: stop - 1, else: low

      islist(val) or is_binary(val) ->
        slice_seq(val, start, stop, mutate)

      true ->
        val
    end
  end

  defp slice_seq(val, start, stop, mutate) do
    vlen = size(val)
    start = if start == nil and stop != nil, do: 0, else: start

    if start == nil do
      val
    else
      s0 = trunc(start)

      {s, e} =
        cond do
          s0 < 0 ->
            e = vlen + s0
            {0, if(e < 0, do: 0, else: e)}

          stop != nil ->
            e0 = trunc(stop)

            cond do
              e0 < 0 -> ee = vlen + e0; {s0, if(ee < 0, do: 0, else: ee)}
              vlen < e0 -> {s0, vlen}
              true -> {s0, e0}
            end

          true ->
            {s0, vlen}
        end

      s = if vlen < s, do: vlen, else: s

      if s > -1 and s <= e and e <= vlen do
        cond do
          islist(val) ->
            sub = Enum.slice(list_items(val), s, e - s)
            if mutate, do: (list_set_items(val, sub, []); val), else: vlist_new(sub)

          true ->
            binary_part(val, s, e - s)
        end
      else
        cond do
          islist(val) -> if mutate, do: (list_set_items(val, [], []); val), else: empty_list()
          true -> @s_mt
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Regex helpers (uniform re_* API over :re/Regex)
  # ---------------------------------------------------------------------------

  defp rx(p) do
    cond do
      is_struct(p, Regex) -> p
      is_binary(p) -> Regex.compile!(p)
      true -> Regex.compile!(js_string(p))
    end
  end

  def re_compile(p, _flags \\ nil), do: rx(p)
  def re_test(p, input), do: Regex.match?(rx(p), if(is_binary(input), do: input, else: js_string(input)))

  def re_find(p, input) do
    case Regex.run(rx(p), if(is_binary(input), do: input, else: js_string(input))) do
      nil -> nil
      groups -> vlist_new(Enum.map(groups, fn g -> g || "" end))
    end
  end

  def re_find_all(p, input) do
    matches = Regex.scan(rx(p), if(is_binary(input), do: input, else: js_string(input)))
    vlist_new(Enum.map(matches, fn groups -> vlist_new(Enum.map(groups, fn g -> g || "" end)) end))
  end

  def re_replace(p, input, repl) do
    str = if(is_binary(input), do: input, else: js_string(input))

    cond do
      is_function(repl) ->
        Regex.replace(rx(p), str, fn whole, caps ->
          js_string(repl.(vlist_new([whole | List.wrap(caps)])))
        end)

      true ->
        # JS-style refs: $& is the whole match (\\0), $1..$9 are captures
        # (\\1..); $$ is a literal $.
        repl_s = if(is_binary(repl), do: repl, else: js_string(repl))

        translated =
          Regex.replace(~r/\$(\$|&|[1-9])/, repl_s, fn _, ref ->
            case ref do
              "$" -> "$"
              "&" -> "\\0"
              d -> "\\" <> d
            end
          end)

        Regex.replace(rx(p), str, translated)
    end
  end
  def re_escape(s), do: escre(s)

  def escre(s \\ nil) do
    str = cond do; is_binary(s) -> s; s == nil -> @s_mt; true -> js_string(s) end

    str
    |> String.to_charlist()
    |> Enum.map(fn c ->
      ch = <<c::utf8>>
      if String.contains?(".*+?^${}()|[]\\", ch), do: "\\" <> ch, else: ch
    end)
    |> Enum.join("")
  end

  @url_unreserved "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"

  def escurl(s \\ nil) do
    str = cond do; is_binary(s) -> s; s == nil -> @s_mt; true -> js_string(s) end

    :binary.bin_to_list(str)
    |> Enum.map(fn b ->
      ch = <<b>>
      if String.contains?(@url_unreserved, ch) do
        ch
      else
        "%" <> String.upcase(String.pad_leading(Integer.to_string(b, 16), 2, "0"))
      end
    end)
    |> Enum.join("")
  end

  # ---------------------------------------------------------------------------
  # JSON-ish serialization / stringify / jsonify
  # ---------------------------------------------------------------------------

  defp esc_json(s) do
    inner =
      s
      |> String.to_charlist()
      |> Enum.map(fn c ->
        case c do
          ?" -> "\\\""
          ?\\ -> "\\\\"
          ?\n -> "\\n"
          ?\r -> "\\r"
          ?\t -> "\\t"
          c when c < 32 -> "\\u" <> String.pad_leading(Integer.to_string(c, 16), 4, "0")
          c -> <<c::utf8>>
        end
      end)
      |> Enum.join("")

    "\"" <> inner <> "\""
  end

  # `func` is what a function value prints as.
  defp json_encode(v, sort \\ false, indent \\ nil, func \\ "null"),
    do: json_enc(v, sort, indent, 0, func)

  defp json_enc(v, sort, indent, level, func) do
    cond do
      v == nil -> "null"
      v == true -> "true"
      v == false -> "false"
      is_number(v) -> num_to_string(v)
      is_binary(v) -> esc_json(v)
      is_function(v) -> func
      v == @skip or v == @delete -> "null"
      islist(v) -> json_list(list_items(v), sort, indent, level, func)
      ismap(v) -> json_map(map_pairs(v), sort, indent, level, func)
      true -> esc_json(js_string(v))
    end
  end

  defp json_list([], _sort, _indent, _level, _func), do: "[]"

  defp json_list(items, sort, nil, level, func) do
    "[" <> Enum.map_join(items, ",", fn x -> json_enc(x, sort, nil, level + 1, func) end) <> "]"
  end

  defp json_list(items, sort, indent, level, func) do
    pad = String.duplicate(" ", indent * (level + 1))
    cpad = String.duplicate(" ", indent * level)
    body = Enum.map_join(items, ",\n", fn x -> pad <> json_enc(x, sort, indent, level + 1, func) end)
    "[\n" <> body <> "\n" <> cpad <> "]"
  end

  defp json_map(pairs, sort, indent, level, func) do
    ks = Enum.map(pairs, &elem(&1, 0))
    ks = if sort, do: Enum.sort(ks), else: ks

    cond do
      ks == [] ->
        "{}"

      indent == nil ->
        "{" <>
          Enum.map_join(ks, ",", fn k ->
            {_, v} = List.keyfind(pairs, k, 0)
            esc_json(k) <> ":" <> json_enc(v, sort, nil, level + 1, func)
          end) <> "}"

      true ->
        pad = String.duplicate(" ", indent * (level + 1))
        cpad = String.duplicate(" ", indent * level)

        body =
          Enum.map_join(ks, ",\n", fn k ->
            {_, v} = List.keyfind(pairs, k, 0)
            pad <> esc_json(k) <> ": " <> json_enc(v, sort, indent, level + 1, func)
          end)

        "{\n" <> body <> "\n" <> cpad <> "}"
    end
  end

  defp has_cycle(v), do: has_cycle(v, MapSet.new())

  defp has_cycle({:vmap, id} = v, seen) do
    if MapSet.member?(seen, id), do: true, else: Enum.any?(map_pairs(v), fn {_, x} -> has_cycle(x, MapSet.put(seen, id)) end)
  end

  defp has_cycle({:vlist, id} = v, seen) do
    if MapSet.member?(seen, id), do: true, else: Enum.any?(list_items(v), fn x -> has_cycle(x, MapSet.put(seen, id)) end)
  end

  defp has_cycle(_, _), do: false

  def stringify(v \\ @noarg, maxlen \\ nil, pretty \\ nil) do
    pr = pretty == true

    cond do
      v == @noarg ->
        if pr, do: "<>", else: @s_mt

      true ->
        valstr =
          cond do
            is_binary(v) -> v
            has_cycle(v) -> "__STRINGIFY_FAILED__"
            true -> String.replace(json_encode(v, true, nil, esc_json(@s_funcviz)), "\"", "")
          end

        valstr =
          if is_number(maxlen) and maxlen > -1 do
            m = trunc(maxlen)

            if m < String.length(valstr) do
              String.slice(valstr, 0, max(0, m - 3)) <> "..."
            else
              valstr
            end
          else
            valstr
          end

        if pr, do: stringify_pretty(valstr), else: valstr
    end
  end

  defp stringify_pretty(valstr) do
    colors = [81, 118, 213, 39, 208, 201, 45, 190, 129, 51, 160, 121, 226, 33, 207, 69]
    c = Enum.map(colors, fn n -> "\e[38;5;" <> Integer.to_string(n) <> "m" end) |> List.to_tuple()
    r = "\e[0m"
    clen = tuple_size(c)

    {_, _, t} =
      String.to_charlist(valstr)
      |> Enum.reduce({0, elem(c, 0), elem(c, 0)}, fn ch, {d, o, t} ->
        chs = <<ch::utf8>>

        cond do
          ch == ?{ or ch == ?[ ->
            d2 = d + 1
            o2 = elem(c, rem(d2, clen))
            {d2, o2, t <> o2 <> chs}

          ch == ?} or ch == ?] ->
            t2 = t <> o <> chs
            d2 = d - 1
            o2 = elem(c, rem(rem(d2, clen) + clen, clen))
            {d2, o2, t2}

          true ->
            {d, o, t <> o <> chs}
        end
      end)

    t <> r
  end

  def jsonify(v \\ nil, flags \\ nil) do
    if v == nil do
      "null"
    else
      indent = getprop(flags, "indent", 2)
      ind = if is_number(indent), do: trunc(indent), else: 2
      str = if ind > 0, do: json_encode(v, false, ind), else: json_encode(v)
      offset = getprop(flags, "offset", 0)
      off = if is_number(offset), do: trunc(offset), else: 0

      if off > 0 do
        lines = String.split(str, "\n")

        case lines do
          [_ | rest] -> "{\n" <> Enum.map_join(rest, "\n", fn l -> String.duplicate(" ", off) <> l end)
          [] -> str
        end
      else
        str
      end
    end
  end

  def pad(s \\ nil, padding \\ nil, padchar \\ nil) do
    str = cond do; is_binary(s) -> s; s == nil -> "null"; true -> stringify(s) end
    p = if is_number(padding), do: trunc(padding), else: 44
    pc = if is_binary(padchar), do: String.slice(padchar <> " ", 0, 1), else: " "

    if p > -1 do
      n = p - String.length(str)
      if n > 0, do: str <> String.duplicate(pc, n), else: str
    else
      n = -p - String.length(str)
      if n > 0, do: String.duplicate(pc, n) <> str, else: str
    end
  end

  # ---------------------------------------------------------------------------
  # join / pathify / replace
  # ---------------------------------------------------------------------------

  def join(arr, sep \\ nil, url \\ nil) do
    if not islist(arr) do
      @s_mt
    else
      sepdef = cond do; sep == nil -> ","; is_binary(sep) -> sep; true -> js_string(sep) end
      single = String.length(sepdef) == 1
      sc = if single, do: sepdef, else: " "
      is_url = url == true
      items = list_items(arr)
      sarr = length(items)

      out =
        items
        |> Enum.filter(&(is_binary(&1) and &1 != @s_mt))
        |> Enum.with_index()
        |> Enum.reduce([], fn {s0, idx}, acc ->
          s =
            if single do
              cond do
                is_url and idx == 0 ->
                  strip_trailing(s0, sc)

                true ->
                  x = if idx > 0, do: strip_leading(s0, sc), else: s0
                  x = if idx < sarr - 1 or not is_url, do: strip_trailing(x, sc), else: x
                  collapse(x, sc)
              end
            else
              s0
            end

          if s != @s_mt, do: acc ++ [s], else: acc
        end)

      Enum.join(out, sepdef)
    end
  end

  defp strip_trailing(s, sc) do
    if String.ends_with?(s, sc) and s != "", do: strip_trailing(String.slice(s, 0, String.length(s) - 1), sc), else: s
  end

  defp strip_leading(s, sc) do
    if String.starts_with?(s, sc) and s != "", do: strip_leading(String.slice(s, 1, String.length(s) - 1), sc), else: s
  end

  defp collapse(s, sc) do
    chars = String.graphemes(s)
    collapse_loop(chars, sc, [])
  end

  defp collapse_loop([], _sc, acc), do: Enum.join(Enum.reverse(acc), "")

  defp collapse_loop([ch | rest], sc, acc) do
    if ch != sc do
      collapse_loop(rest, sc, [ch | acc])
    else
      {run, rest2} = take_run(rest, sc, [ch])
      before_non = acc != [] and hd(acc) != sc
      after_non = rest2 != []

      if before_non and after_non do
        collapse_loop(rest2, sc, [sc | acc])
      else
        collapse_loop(rest2, sc, Enum.reverse(run) ++ acc)
      end
    end
  end

  defp take_run([ch | rest], sc, acc) when ch == sc, do: take_run(rest, sc, [ch | acc])
  defp take_run(rest, _sc, acc), do: {Enum.reverse(acc), rest}

  def joinurl(arr), do: join(arr, "/", true)

  def replace(s, from, to) do
    ts = typify(s)

    rs =
      cond do
        Bitwise.band(@t_string, ts) == 0 -> stringify(s)
        Bitwise.band(Bitwise.bor(@t_noval, @t_null), ts) > 0 -> @s_mt
        true -> stringify(s)
      end

    to_s = if is_binary(to), do: to, else: js_string(to)

    cond do
      is_binary(from) and from != "" -> String.replace(rs, from, to_s)
      is_struct(from, Regex) -> Regex.replace(from, rs, to_s)
      true -> rs
    end
  end

  def pathify(v \\ @noarg, startin \\ nil, endin \\ nil) do
    absent = v == @noarg
    val = if absent, do: nil, else: v

    path =
      cond do
        islist(val) -> list_items(val)
        iskey(val) -> [val]
        true -> nil
      end

    start = if is_number(startin), do: if(startin > -1, do: trunc(startin), else: 0), else: 0
    endn = if is_number(endin), do: if(endin > -1, do: trunc(endin), else: 0), else: 0

    pathstr =
      if path != nil and start >= 0 do
        len = length(path)
        e = max(0, len - endn)
        s = if start > len, do: len, else: start
        sub = if s <= e, do: Enum.slice(path, s, e - s), else: []

        if sub == [] do
          "<root>"
        else
          sub
          |> Enum.filter(&iskey/1)
          |> Enum.map(fn p ->
            cond do
              is_integer(p) -> num_to_string(p)
              is_float(p) -> num_to_string(Float.floor(p))
              true -> String.replace(js_string(p), ".", @s_mt)
            end
          end)
          |> Enum.join(".")
        end
      else
        nil
      end

    if pathstr == nil do
      "<unknown-path" <> (if absent, do: @s_mt, else: @s_cn <> stringify(val, 47)) <> ">"
    else
      pathstr
    end
  end

  # ---------------------------------------------------------------------------
  # walk / merge
  # ---------------------------------------------------------------------------

  def walk(val, opts \\ []) do
    before = Keyword.get(opts, :before)
    aft = Keyword.get(opts, :after)
    maxdepth = Keyword.get(opts, :maxdepth)
    key = Keyword.get(opts, :key)
    parent = Keyword.get(opts, :parent)
    path = Keyword.get(opts, :path)
    path = if path == nil, do: empty_list(), else: path
    depth = size(path)
    out = if before == nil, do: val, else: before.(key, val, parent, path)
    md = if is_number(maxdepth) and maxdepth >= 0, do: trunc(maxdepth), else: @maxdepth

    if md == 0 or (md > 0 and md <= depth) do
      out
    else
      if isnode(out) do
        {_, id} = out
        prefix = list_items(path)
        # Its write back raises, as every write to a condensed map does.
        condensed = iscondensed(out)

        # A read copies all a node holds and a write puts it back, so only a
        # child that its visit replaced is written back. Once a visit has written
        # to the node, from any process, each later child is read anew and
        # written back, as the canonical does.
        walked = stamp(id)

        Enum.reduce(items_pairs(out), walked, fn {ckey, held}, walked ->
          child = if walked == stamp(id), do: held, else: getprop_raw(out, ckey)
          childpath = vlist_new(prefix ++ [ckey])

          result =
            walk(child, before: before, after: aft, maxdepth: md, key: ckey, parent: out, path: childpath)

          own = walked == stamp(id)
          if not own or condensed or result !== child, do: setprop(out, ckey, result)
          if own, do: stamp(id), else: walked
        end)
      end

      if aft == nil, do: out, else: aft.(key, out, parent, path)
    end
  end

  defp grow(a, n) do
    if size(a) <= n do
      setprop(a, size(a), nil)
      grow(a, n)
    end
  end

  def merge(objs, maxdepth \\ nil) do
    md = if is_number(maxdepth), do: if(maxdepth < 0, do: 0, else: trunc(maxdepth)), else: @maxdepth

    if not islist(objs) do
      objs
    else
      items = list_items(objs)
      lenlist = length(items)

      cond do
        lenlist == 0 ->
          nil

        lenlist == 1 ->
          Enum.at(items, 0)

        true ->
          out0 = getprop(objs, 0, empty_map())
          out = merge_loop(objs, lenlist, md, out0)

          if md == 0 do
            o = getprop(objs, lenlist - 1)
            cond do; islist(o) -> empty_list(); ismap(o) -> empty_map(); true -> o end
          else
            out
          end
      end
    end
  end

  defp merge_loop(_objs, _lenlist, _md, out, oi \\ 1)

  defp merge_loop(objs, lenlist, md, out, oi) do
    if oi >= lenlist do
      out
    else
      obj = lookup_(objs, oi)

      out2 =
        if not isnode(obj) do
          obj
        else
          cur = vlist_new([out])
          dst = vlist_new([out])

          before = fn key, val, _parent, path ->
            pi = size(path)

            cond do
              md <= pi ->
                grow(cur, pi)
                setprop(cur, pi, val)
                if pi > 0, do: setprop(getelem(cur, pi - 1), key, val)
                nil

              not isnode(val) ->
                grow(cur, pi)
                setprop(cur, pi, val)
                val

              true ->
                grow(dst, pi)
                grow(cur, pi)
                dnew = if pi > 0, do: getprop(getelem(dst, pi - 1), key), else: getelem(dst, pi)
                setprop(dst, pi, dnew)
                tval = getelem(dst, pi)

                if (islist(val) and islist(tval)) or (ismap(val) and ismap(tval)) do
                  setprop(cur, pi, tval)
                  val
                else
                  # Otherwise the override wins: it is copied, taking nothing
                  # from the destination, so no later merge writes into it.
                  setprop(cur, pi, if(islist(val), do: empty_list(), else: empty_map()))
                  setprop(dst, pi, nil)
                  val
                end
            end
          end

          aft = fn key, vv, parent, path ->
            ci = size(path)

            if ci < 1 do
              if size(cur) > 0, do: getelem(cur, 0), else: vv
            else
              target = if ci - 1 < size(cur), do: getelem(cur, ci - 1), else: nil
              value = if ci < size(cur), do: getelem(cur, ci), else: nil
              setprop(target, key, value)
              # walk writes this back into the override, so it is the
              # override's own child, leaving the override unchanged.
              lookup_(parent, key)
            end
          end

          walk(obj, before: before, after: aft)
        end

      merge_loop(objs, lenlist, md, out2, oi + 1)
    end
  end

  # ---------------------------------------------------------------------------
  # getpath / setpath
  # ---------------------------------------------------------------------------

  defp idef(injdef, field) do
    cond do
      isinj(injdef) ->
        case field do
          "base" -> ig(injdef, :base)
          "dparent" -> ig(injdef, :dparent)
          "meta" -> ig(injdef, :meta)
          "key" -> ig(injdef, :key)
          "dpath" -> ig(injdef, :dpath)
          "handler" -> ig(injdef, :handler)
        end

      injdef == nil ->
        nil

      true ->
        getprop(injdef, field)
    end
  end

  defp dummy_inj, do: new_inj(nil, vmap_new([{@s_dtop, nil}]))

  def getpath(store, path, injdef \\ nil) do
    parts =
      cond do
        islist(path) -> pathparts_(list_items(path))
        is_binary(path) -> String.split(path, ".")
        is_number(path) -> [num_to_string(path)]
        true -> nil
      end

    condensed = parts != nil and iscondensed(store)

    cond do
      parts == nil ->
        nil

      # Reads only the nodes on the path. A base changes what the path
      # resolves against, so that read walks the expanded copy instead.
      condensed and idef(injdef, "base") == nil ->
        condensematerialise_(store, condensewalk_(store, lookup_(store, @s_condroot), parts))

      true ->
        getpath_parts(if(condensed, do: expand(store), else: store), path, parts, injdef)
    end
  end

  # A number part reads as it prints; any part neither string nor number misses.
  defp pathparts_(items) do
    if Enum.all?(items, &(is_binary(&1) or is_number(&1))), do: Enum.map(items, &mapkey/1), else: nil
  end

  defp getpath_parts(store, path, parts, injdef) do
    has_inj = injdef != nil
    base = idef(injdef, "base")
    dparent = idef(injdef, "dparent")
    inj_meta = idef(injdef, "meta")
    inj_key = idef(injdef, "key")
    dpath = idef(injdef, "dpath")
    src = if iskey(base), do: getprop(store, base, store), else: store
    numparts = length(parts)

    val =
      cond do
        path == nil or store == nil or (numparts == 1 and Enum.at(parts, 0) == @s_mt) or numparts == 0 ->
          src

        true ->
          val0 = if numparts == 1, do: getprop(store, Enum.at(parts, 0)), else: store

          if isfunc(val0) do
            val0
          else
            {val1, parts1} =
              case if(is_binary(Enum.at(parts, 0)), do: Regex.run(@r_meta_path, Enum.at(parts, 0)), else: nil) do
                [_, g1, _, g3] when inj_meta != nil and has_inj ->
                  {getprop(inj_meta, g1), List.replace_at(parts, 0, g3)}

                _ ->
                  {src, parts}
              end

            getpath_loop(store, parts1, 0, val1, has_inj, inj_key, inj_meta, src, dparent, dpath)
          end
      end

    handler = idef(injdef, "handler")

    if has_inj and isfunc(handler) do
      ref = pathify(path)
      if isinj(injdef), do: handler.(injdef, val, ref, store), else: handler.(dummy_inj(), val, ref, store)
    else
      val
    end
  end

  defp count_ascends(parts, pi, acc) do
    if pi + 1 < length(parts) and Enum.at(parts, pi + 1) == @s_mt do
      count_ascends(parts, pi + 1, acc + 1)
    else
      {acc, pi}
    end
  end

  defp getpath_loop(store, parts, pi, val, has_inj, inj_key, inj_meta, src, dparent, dpath) do
    numparts = length(parts)

    if val == nil or pi >= numparts do
      val
    else
      raw = Enum.at(parts, pi)

      part0 =
        cond do
          has_inj and raw == @s_dkey -> if inj_key != nil, do: inj_key, else: raw
          is_binary(raw) and String.starts_with?(raw, "$GET:") -> stringify(getpath(src, slice(raw, 5, -1)))
          is_binary(raw) and String.starts_with?(raw, "$REF:") -> stringify(getpath(getprop(store, @s_dspec), slice(raw, 5, -1)))
          has_inj and is_binary(raw) and String.starts_with?(raw, "$META:") -> stringify(getpath(inj_meta, slice(raw, 6, -1)))
          true -> raw
        end

      part =
        cond do
          not is_binary(part0) -> strkey(part0)
          String.contains?(part0, "$") -> String.replace(part0, "$$", "$")
          true -> part0
        end

      if part == @s_mt do
        {ascends, pi2} = count_ascends(parts, pi, 0)

        if has_inj and ascends > 0 do
          ascends2 = if pi2 == numparts - 1, do: ascends - 1, else: ascends

          if ascends2 == 0 do
            getpath_loop(store, parts, pi2 + 1, dparent, has_inj, inj_key, inj_meta, src, dparent, dpath)
          else
            tail = Enum.drop(parts, pi2 + 1)
            fullpath = flatten(vlist_new([slice(dpath, -ascends2), vlist_new(tail)]))
            if ascends2 <= size(dpath), do: getpath(store, fullpath), else: nil
          end
        else
          getpath_loop(store, parts, pi2 + 1, dparent, has_inj, inj_key, inj_meta, src, dparent, dpath)
        end
      else
        getpath_loop(store, parts, pi + 1, getprop(val, part), has_inj, inj_key, inj_meta, src, dparent, dpath)
      end
    end
  end

  def setpath(store, path, val, injdef \\ nil) do
    if iscondensed(store), do: raise(Voxgig.Struct.Error, message: @condense_immutable)
    ptype = typify(path)

    parts =
      cond do
        Bitwise.band(@t_list, ptype) > 0 -> vlist_new(list_items(path))
        Bitwise.band(@t_string, ptype) > 0 -> vlist_new(String.split(path, "."))
        Bitwise.band(@t_number, ptype) > 0 -> vlist_new([path])
        true -> nil
      end

    if parts == nil do
      nil
    else
      base = if injdef != nil, do: idef(injdef, "base"), else: nil
      numparts = size(parts)
      parent0 = if iskey(base), do: getprop(store, base, store), else: store
      parent = setpath_walk(parts, numparts, parent0, 0)

      if is_delete(val) do
        delprop(parent, getelem(parts, -1))
      else
        setprop(parent, getelem(parts, -1), val)
      end

      parent
    end
  end

  defp setpath_walk(parts, numparts, parent, pi) do
    if pi >= numparts - 1 do
      parent
    else
      pkey = getelem(parts, pi)
      np0 = getprop(parent, pkey)

      np =
        if not isnode(np0) do
          nextpart = getelem(parts, pi + 1)
          nn = if Bitwise.band(@t_number, typify(nextpart)) > 0, do: empty_list(), else: empty_map()
          setprop(parent, pkey, nn)
          nn
        else
          np0
        end

      setpath_walk(parts, numparts, np, pi + 1)
    end
  end

  # ---------------------------------------------------------------------------
  # Injection
  # ---------------------------------------------------------------------------

  defp new_inj(val, parent) do
    vinj_new(%{
      mode: @m_val,
      full: false,
      keyi: 0,
      keys: vlist_new([@s_dtop]),
      key: @s_dtop,
      ival: val,
      parent: parent,
      path: vlist_new([@s_dtop]),
      nodes: vlist_new([parent]),
      handler: &inject_handler/4,
      errs: empty_list(),
      meta: empty_map(),
      dparent: nil,
      dpath: vlist_new([@s_dtop]),
      base: @s_dtop,
      modify: nil,
      prior: nil,
      extra: nil,
      root: nil,
      named: false
    })
  end

  defp inj_descend(inj) do
    meta = ig(inj, :meta)

    if ismap(meta) do
      d = case getprop(meta, "__d") do; n when is_number(n) -> n; _ -> 0 end
      setprop(meta, "__d", d + 1)
    end

    parentkey = getelem(ig(inj, :path), -2)

    cond do
      ig(inj, :dparent) == nil ->
        if size(ig(inj, :dpath)) > 1 do
          is_(inj, :dpath, vlist_new(list_items(ig(inj, :dpath)) ++ [parentkey]))
        end

      parentkey != nil ->
        is_(inj, :dparent, getprop(ig(inj, :dparent), parentkey))
        lastpart = getelem(ig(inj, :dpath), -1)

        if lastpart == "$:" <> js_string(parentkey) do
          is_(inj, :dpath, slice(ig(inj, :dpath), -1))
        else
          is_(inj, :dpath, vlist_new(list_items(ig(inj, :dpath)) ++ [parentkey]))
        end

      true ->
        :ok
    end

    ig(inj, :dparent)
  end

  defp inj_child(inj, keyi, keys) do
    key = strkey(getelem(keys, keyi))
    val = ig(inj, :ival)

    vinj_new(%{
      mode: ig(inj, :mode),
      full: ig(inj, :full),
      keyi: keyi,
      keys: keys,
      key: key,
      ival: getprop(val, key),
      parent: val,
      path: vlist_new(list_items(ig(inj, :path)) ++ [key]),
      nodes: vlist_new(list_items(ig(inj, :nodes)) ++ [val]),
      handler: ig(inj, :handler),
      errs: ig(inj, :errs),
      meta: ig(inj, :meta),
      base: ig(inj, :base),
      modify: ig(inj, :modify),
      prior: inj,
      dpath: vlist_new(list_items(ig(inj, :dpath))),
      dparent: ig(inj, :dparent),
      extra: ig(inj, :extra),
      root: ig(inj, :root),
      named: false
    })
  end

  defp inj_setval(inj, val, ancestor \\ 1) do
    {target, key} =
      if ancestor < 2 do
        {ig(inj, :parent), ig(inj, :key)}
      else
        {getelem(ig(inj, :nodes), -ancestor), getelem(ig(inj, :path), -ancestor)}
      end

    cond do
      # A list keeps the removed slot as a hole until inject's loop ends.
      val == nil and ancestor < 2 and islist(target) -> setprop(target, key, @skip)
      val == nil -> delprop(target, key)
      val == @heldnull -> setprop(target, key, nil)
      true -> setprop(target, key, val)
    end
  end

  # ---------------------------------------------------------------------------
  # inject
  # ---------------------------------------------------------------------------

  def inject(val, store, injdef \\ nil) do
    inj =
      if isinj(injdef) do
        injdef
      else
        parent = vmap_new([{@s_dtop, val}])
        i = new_inj(val, parent)
        is_(i, :dparent, store)
        is_(i, :errs, getprop(store, @s_derrs, empty_list()))
        if ismap(ig(i, :meta)), do: setprop(ig(i, :meta), "__d", 0)
        is_(i, :root, parent)

        if injdef != nil do
          if getprop(injdef, "modify") != nil, do: is_(i, :modify, getprop(injdef, "modify"))
          if getprop(injdef, "extra") != nil, do: is_(i, :extra, getprop(injdef, "extra"))
          if getprop(injdef, "meta") != nil, do: is_(i, :meta, getprop(injdef, "meta"))
          if getprop(injdef, "handler") != nil, do: is_(i, :handler, getprop(injdef, "handler"))
        end

        i
      end

    inj_descend(inj)
    is_(inj, :named, false)

    rv =
      cond do
        isnode(val) ->
          nodekeys =
            if ismap(val) do
              ks = Enum.map(map_pairs(val), &elem(&1, 0))
              normal = ks |> Enum.filter(fn k -> not String.contains?(k, "`$") end) |> Enum.sort()
              trans = ks |> Enum.filter(fn k -> String.contains?(k, "`$") end) |> Enum.sort()
              is_(inj, :named, normal != [])
              normal ++ trans
            else
              n = length(list_items(val))
              if n == 0, do: [], else: Enum.map(0..(n - 1), &Integer.to_string/1)
            end

          inject_loop(inj, val, store, nodekeys, 0)
          if islist(val), do: list_set_items(val, Enum.reject(list_items(val), &is_skip/1), [])
          val

        is_binary(val) ->
          is_(inj, :mode, @m_val)
          nv = injectstr(val, store, inj)
          if not is_skip(nv), do: inj_setval(inj, nv)
          if nv == @heldnull, do: nil, else: nv

        true ->
          val
      end

    if ig(inj, :modify) != nil and not is_skip(rv) do
      mkey = ig(inj, :key)
      mparent = ig(inj, :parent)
      mval = getprop(mparent, mkey)
      ig(inj, :modify).(if(is_skip(mval), do: nil, else: mval), mkey, mparent, inj)
    end

    is_(inj, :ival, rv)

    cond do
      # Read literally: a null a list directive set at $TOP is the result,
      # and a $TOP a directive removed leaves no value.
      ig(inj, :prior) == nil and ig(inj, :root) != nil ->
        lookup_(ig(inj, :root), @s_dtop)

      ig(inj, :key) == @s_dtop and ig(inj, :parent) != nil and haskey(ig(inj, :parent), @s_dtop) ->
        getprop(ig(inj, :parent), @s_dtop)

      true ->
        rv
    end
  end

  defp inject_loop(inj, val, store, nodekeys, nki) do
    if nki >= length(nodekeys) do
      :ok
    else
      childinj = inj_child(inj, nki, vlist_new(nodekeys))
      nodekey = ig(childinj, :key)
      is_(childinj, :mode, @m_keypre)
      prekey = injectstr(js_string(nodekey), store, childinj)
      nk1 = Enum.map(list_items(ig(childinj, :keys)), &js_string/1)

      nk2 =
        if prekey != nil do
          is_(childinj, :ival, getprop(val, prekey))
          is_(childinj, :mode, @m_val)
          inject(ig(childinj, :ival), store, childinj)
          _ = Enum.map(list_items(ig(childinj, :keys)), &js_string/1)
          is_(childinj, :mode, @m_keypost)
          injectstr(js_string(nodekey), store, childinj)
          Enum.map(list_items(ig(childinj, :keys)), &js_string/1)
        else
          nk1
        end

      inject_loop(inj, val, store, nk2, ig(childinj, :keyi) + 1)
    end
  end

  defp inject_handler(inj, val, ref, store) do
    iscmd = isfunc(val) and (ref == nil or (is_binary(ref) and String.starts_with?(ref, @s_ds)))

    cond do
      iscmd ->
        val.(inj, val, ref, store)

      ig(inj, :mode) == @m_val and ig(inj, :full) ->
        inj_setval(inj, val)
        val

      true ->
        val
    end
  end

  # @r_inject_full backtracks quadratically on an unclosed string, so it runs
  # only where it matches: the second backtick is the last character.
  defp injectfull(val) do
    n = byte_size(val)

    if n > 1 and :binary.first(val) == ?` and :binary.match(val, "`", scope: {1, n - 1}) == {n - 1, 1},
      do: Regex.run(@r_inject_full, val)
  end

  defp injectstr(val, store, inj) do
    if val == @s_mt do
      @s_mt
    else
      case injectfull(val) do
        [_, pathref0] ->
          if inj != nil, do: is_(inj, :full, true)

          pathref =
            if String.length(pathref0) > 3,
              do: pathref0 |> String.replace("$BT", @s_bt) |> String.replace("$DS", @s_ds),
              else: pathref0

          getpath(store, pathref, inj)

        _ ->
          out =
            Regex.replace(@r_inject_part, val, fn _whole, ref0 ->
              ref =
                if String.length(ref0) > 3,
                  do: ref0 |> String.replace("$BT", @s_bt) |> String.replace("$DS", @s_ds),
                  else: ref0

              if inj != nil, do: is_(inj, :full, false)
              found = getpath(store, ref, inj)

              cond do
                found == nil -> @s_mt
                is_binary(found) -> if found == "__NULL__", do: "null", else: found
                isfunc(found) -> @s_mt
                true -> try do; json_encode(found); rescue _ -> stringify(found) end
              end
            end)

          if inj != nil and isfunc(ig(inj, :handler)) do
            is_(inj, :full, true)
            ig(inj, :handler).(inj, out, val, store)
          else
            out
          end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # transform commands
  # ---------------------------------------------------------------------------

  defp transform_delete(inj, _v, _r, _s) do
    inj_setval(inj, nil)
    nil
  end

  defp transform_copy(inj, _v, _r, _s) do
    if not check_placement(4, "COPY", @t_any, inj) do
      nil
    else
      out = lookup_(ig(inj, :dparent), ig(inj, :key))
      inj_setval(inj, out)
      out
    end
  end

  defp transform_key(inj, _v, _r, _s) do
    if ig(inj, :mode) != @m_val do
      nil
    else
      keyspec = lookup_(ig(inj, :parent), @s_bkey)

      if keyspec != nil do
        delprop(ig(inj, :parent), @s_bkey)
        getprop(ig(inj, :dparent), keyspec)
      else
        anno = lookup_(ig(inj, :parent), @s_banno)
        fromanno = lookup_(anno, @s_key)
        if fromanno != nil, do: fromanno, else: getelem(ig(inj, :path), -2)
      end
    end
  end

  defp transform_anno(inj, _v, _r, _s) do
    delprop(ig(inj, :parent), @s_banno)
    nil
  end

  defp transform_merge(inj, _v, _r, _s) do
    cond do
      ig(inj, :mode) == @m_keypre ->
        ig(inj, :key)

      ig(inj, :mode) == @m_keypost ->
        args0 = getprop(ig(inj, :parent), ig(inj, :key))
        args = if islist(args0), do: args0, else: vlist_new([args0])
        inj_setval(inj, nil)
        mergelist = flatten(vlist_new([vlist_new([ig(inj, :parent)]), args, vlist_new([clone(ig(inj, :parent))])]))
        merge(mergelist)
        ig(inj, :key)

      true ->
        nil
    end
  end

  defp transform_each(inj, _v, _r, store) do
    args =
      if check_placement(4, "EACH", @t_list, inj) do
        if islist(ig(inj, :keys)), do: slice(ig(inj, :keys), 0, 1, true)
        source_args(inj, "EACH", slice(ig(inj, :parent), 1))
      end

    if args == nil do
      nil
    else
      {srcpath, child_tm} = args
      srcstore = getprop(store, ig(inj, :base), store)
      src = getpath(srcstore, srcpath, inj)
      tkey = getelem(ig(inj, :path), -2)
      nodes = ig(inj, :nodes)
      target = (fn -> t = getelem(nodes, -2); if t == nil, do: getelem(nodes, -1), else: t end).()
      rval = vlist_new([])

      if isnode(src) do
        tval_items =
          cond do
            islist(src) ->
              Enum.map(list_items(src), fn _ -> clone(child_tm) end)

            ismap(src) ->
              Enum.map(map_pairs(src), fn {k, _} ->
                cc = clone(child_tm)
                if ismap(cc), do: setprop(cc, @s_banno, vmap_new([{@s_key, k}]))
                cc
              end)

            true ->
              []
          end

        tval = vlist_new(tval_items)

        tcurrent =
          cond do
            ismap(src) -> vlist_new(Enum.map(map_pairs(src), &elem(&1, 1)))
            islist(src) -> vlist_new(list_items(src))
            true -> src
          end

        if tval_items != [] do
          path = ig(inj, :path)
          ckey = getelem(path, -2)
          plist = list_items(path)
          tpath = if plist == [], do: vlist_new([]), else: vlist_new(Enum.take(plist, length(plist) - 1))
          dpath0 = [@s_dtop]

          dpath0 =
            if is_binary(srcpath) and srcpath != @s_mt do
              dpath0 ++ (String.split(srcpath, ".") |> Enum.filter(&(&1 != @s_mt)))
            else
              dpath0
            end

          dpath0 = if ckey != nil, do: dpath0 ++ ["$:" <> js_string(ckey)], else: dpath0
          tcur = vmap_new([{js_string(ckey), tcurrent}])

          {tcur, dpath0} =
            if size(tpath) > 1 do
              pkey = getelem(path, -3, @s_dtop)
              {vmap_new([{js_string(pkey), tcur}]), dpath0 ++ ["$:" <> js_string(pkey)]}
            else
              {tcur, dpath0}
            end

          tinj = inj_child(inj, 0, if(ckey != nil, do: vlist_new([ckey]), else: vlist_new([])))
          is_(tinj, :path, tpath)
          nlist = list_items(nodes)
          is_(tinj, :nodes, if(nlist == [], do: vlist_new([]), else: vlist_new(Enum.take(nlist, length(nlist) - 1))))
          is_(tinj, :parent, if(size(ig(tinj, :nodes)) > 0, do: getelem(ig(tinj, :nodes), -1), else: nil))
          if ckey != nil and ig(tinj, :parent) != nil, do: setprop(ig(tinj, :parent), ckey, tval)
          is_(tinj, :ival, tval)
          is_(tinj, :dpath, vlist_new(dpath0))
          is_(tinj, :dparent, tcur)
          inject(tval, store, tinj)
          rval = ig(tinj, :ival)
          setprop(target, tkey, rval)
          if islist(rval) and size(rval) > 0, do: getelem(rval, 0), else: nil
        else
          setprop(target, tkey, rval)
          if islist(rval) and size(rval) > 0, do: getelem(rval, 0), else: nil
        end
      else
        setprop(target, tkey, rval)
        nil
      end
    end
  end

  # The source path and the child of a command, or nil where one is refused.
  defp source_args(inj, ijname, args) do
    res = injector_args([@t_string, @t_any], args)
    err = getelem(res, 0)

    if err != nil do
      push_err(inj, "$" <> ijname <> ": " <> js_string(err))
      nil
    else
      {getelem(res, 1), getelem(res, 2)}
    end
  end

  defp transform_pack(inj, _v, _r, store) do
    cond do
      not check_placement(1, "PACK", @t_map, inj) ->
        nil

      true ->
        path = ig(inj, :path)
        nodes = ig(inj, :nodes)
        args = source_args(inj, "PACK", getprop(ig(inj, :parent), ig(inj, :key)))

        if args == nil do
          nil
        else
          {srcpath, origchildspec} = args
          tkey = getelem(path, -2)
          pathsize = size(path)
          target = (fn -> t = getelem(nodes, pathsize - 2); if t == nil, do: getelem(nodes, pathsize - 1), else: t end).()
          srcstore = getprop(store, ig(inj, :base), store)
          src0 = getpath(srcstore, srcpath, inj)

          src =
            if not islist(src0) do
              if ismap(src0) do
                vlist_new(
                  Enum.map(items_pairs(src0), fn {k, node} ->
                    setprop(node, @s_banno, vmap_new([{@s_key, k}]))
                    node
                  end)
                )
              else
                nil
              end
            else
              src0
            end

          if src == nil do
            nil
          else
            keypath = getprop(origchildspec, @s_bkey)
            childspec = delprop(origchildspec, @s_bkey)
            child = getprop(childspec, @s_bval, childspec)
            tval = empty_map()

            Enum.each(items_pairs(src), fn {srckey, srcnode} ->
              k =
                cond do
                  keypath == nil -> srckey
                  is_binary(keypath) and String.starts_with?(keypath, @s_bt) -> inject(keypath, merge(vlist_new([empty_map(), store, vmap_new([{@s_dtop, srcnode}])]), 1))
                  true -> getpath(srcnode, keypath, inj)
                end

              tchild = clone(child)
              setprop(tval, k, tchild)
              anno = getprop(srcnode, @s_banno)
              if anno == nil, do: delprop(tchild, @s_banno), else: setprop(tchild, @s_banno, anno)
            end)

            rval =
              if not isempty(tval) do
                tsrc = empty_map()

                list_items(src)
                |> Enum.with_index()
                |> Enum.each(fn {node, i} ->
                  kn =
                    cond do
                      keypath == nil -> i
                      is_binary(keypath) and String.starts_with?(keypath, @s_bt) -> inject(keypath, merge(vlist_new([empty_map(), store, vmap_new([{@s_dtop, node}])]), 1))
                      true -> getpath(node, keypath, inj)
                    end

                  setprop(tsrc, kn, node)
                end)

                tpath = slice(ig(inj, :path), -1)
                ckey = getelem(ig(inj, :path), -2)
                dpath = flatten(vlist_new([@s_dtop, vlist_new(String.split(srcpath, ".")), "$:" <> js_string(ckey)]))

                tcur =
                  if size(tpath) > 1 do
                    pkey = getelem(ig(inj, :path), -3, @s_dtop)
                    setprop(dpath, size(dpath), "$:" <> js_string(pkey))
                    vmap_new([{js_string(pkey), vmap_new([{js_string(ckey), tsrc}])}])
                  else
                    vmap_new([{js_string(ckey), tsrc}])
                  end

                tinj = inj_child(inj, 0, vlist_new([ckey]))
                is_(tinj, :path, tpath)
                is_(tinj, :nodes, slice(ig(inj, :nodes), -1))
                is_(tinj, :parent, getelem(ig(tinj, :nodes), -1))
                is_(tinj, :ival, tval)
                is_(tinj, :dpath, dpath)
                is_(tinj, :dparent, tcur)
                inject(tval, store, tinj)
                ig(tinj, :ival)
              else
                empty_map()
              end

            setprop(target, tkey, rval)
            nil
          end
        end
    end
  end

  defp transform_ref(inj, _val, _r, store) do
    if ig(inj, :mode) != @m_val do
      nil
    else
      refpath = lookup_(ig(inj, :parent), 1)
      is_(inj, :keyi, size(ig(inj, :keys)))
      spec_func = getprop(store, @s_dspec)

      if not isfunc(spec_func) do
        nil
      else
        spec = spec_func.(inj, nil, "", store)
        # A relative path starts where this slot is, so .x is a sibling.
        dpath = slice(ig(inj, :path), 1, -2)
        refinj = vmap_new([{"dpath", dpath}, {"dparent", getpath(spec, dpath)}])
        ref = getpath(spec, refpath, refinj)
        refv = refchain_(spec, refinj, ref, ref, [refpath])
        flag = vlist_new([false])

        if isnode(refv) do
          walk(refv, after: fn _k, v2, _p, _path ->
            if v2 == "`$REF`", do: setprop(flag, 0, true)
            v2
          end)
        end

        has_sub = getelem(flag, 0) == true

        # A recursive reference stops where the data does.
        tval = getpath(store, slice(ig(inj, :path), 0, size(ig(inj, :path)) - 1))
        rval = if not has_sub or tval != nil, do: clone(refv), else: nil

        # The enclosing loop injects the referenced spec in this list's place, so
        # neither this pass nor this element leaves a value for modify to check.
        grandparent = inj_setval(inj, rval, 2)
        prior = ig(inj, :prior)

        if prior != nil do
          is_(prior, :modify, nil)
          if islist(grandparent) or rval != nil, do: is_(prior, :keyi, ig(prior, :keyi) - 1)
        end

        @skip
      end
    end
  end

  # A chain of references that comes back to a path it has named names nothing.
  defp refchain_(spec, refinj, ref, next, seen) do
    if islist(next) and lookup_(next, 0) == "`$REF`" do
      nextpath = lookup_(next, 1)

      if nextpath in seen,
        do: nil,
        else: refchain_(spec, refinj, ref, getpath(spec, nextpath, refinj), [nextpath | seen])
    else
      ref
    end
  end

  defp formatter_tbl do
    %{
      "identity" => fn _k, v -> v end,
      "upper" => fn _k, v -> if isnode(v), do: v, else: String.upcase(js_string(v)) end,
      "lower" => fn _k, v -> if isnode(v), do: v, else: String.downcase(js_string(v)) end,
      "string" => fn _k, v -> if isnode(v), do: v, else: js_string(v) end,
      "number" => fn _k, v ->
        if isnode(v) do
          v
        else
          n = finite_number(v)
          if is_intish(n), do: trunc(n), else: n
        end
      end,
      "integer" => fn _k, v -> if isnode(v), do: v, else: trunc(finite_number(v)) end,
      "concat" => fn k, v ->
        if k == nil and islist(v) do
          join(items_v(v, fn {_, x} -> if isnode(x), do: @s_mt, else: js_string(x) end), @s_mt)
        else
          v
        end
      end
    }
  end

  defp finite_number(v) do
    n = js_number(v)
    if n == nil or abs(n) >= @infinity, do: 0, else: n
  end

  # JavaScript's Number(v) over a scalar: nil where it holds no number.
  defp js_number(v) when is_number(v), do: v
  defp js_number(true), do: 1
  defp js_number(false), do: 0

  defp js_number(v) when is_binary(v) do
    text = String.trim(v)

    cond do
      text == "" -> 0
      text in ["Infinity", "+Infinity"] -> @infinity
      text == "-Infinity" -> -@infinity
      Regex.match?(@r_radix, text) -> radix_number(text)
      true -> decimal_number(Regex.named_captures(@r_decimal, text))
    end
  end

  defp js_number(_), do: nil

  # String.to_float wants a digit on both sides of the point, and raises past the largest float.
  defp decimal_number(nil), do: nil

  defp decimal_number(%{"sign" => sign, "whole" => whole, "part" => part, "power" => power}) do
    power = if power == "", do: "0", else: power

    n =
      try do
        String.to_float("0" <> whole <> "." <> part <> "0e" <> power)
      rescue
        ArgumentError -> @infinity
      end

    if sign == "-", do: -n, else: n
  end

  # The digits after a 0x, 0o or 0b, rounded once however many there are.
  defp radix_number(<<?0, mark, digits::binary>>) do
    bits = %{?x => 4, ?o => 3, ?b => 1}[Bitwise.bor(mark, 32)]

    {n, shift} =
      for <<c <- digits>>, reduce: {0, 0} do
        {n, shift} ->
          digit = String.to_integer(<<c>>, 16)

          cond do
            n < 0x100000000000000 -> {Bitwise.bsl(n, bits) + digit, shift}
            digit == 0 -> {n, shift + bits}
            true -> {Bitwise.bor(n, 1), shift + bits}
          end
      end

    Bitwise.bsl(trunc(n * 1.0), shift)
  end

  def check_placement(modes, ijname, parent_types, inj) do
    modenum = mode_to_num(ig(inj, :mode))

    cond do
      Bitwise.band(modes, modenum) == 0 ->
        allowed = Enum.filter([1, 2, 4], fn m -> Bitwise.band(modes, m) != 0 end)
        placements = allowed |> Enum.map(fn m -> if m == 4, do: "value", else: "key" end) |> Enum.join(",")
        cur = if modenum == 4, do: "value", else: "key"
        push_err(inj, "$" <> ijname <> ": invalid placement as " <> cur <> ", expected: " <> placements <> ".")
        false

      not isempty(parent_types) ->
        ptype = typify(ig(inj, :parent))

        if Bitwise.band(parent_types, ptype) == 0 do
          push_err(inj, "$" <> ijname <> ": invalid placement in parent " <> typename(ptype) <> ", expected: " <> typename(parent_types) <> ".")
          false
        else
          true
        end

      true ->
        true
    end
  end

  def injector_args(arg_types, args) do
    numargs = length(arg_types)
    found = injector_args_loop(arg_types, args, 0, numargs, List.duplicate(nil, 1 + numargs))
    vlist_new(found)
  end

  defp injector_args_loop(arg_types, args, argi, numargs, found) do
    if argi >= numargs do
      found
    else
      arg = getelem(args, argi)
      arg_type = typify(arg)
      at = Enum.at(arg_types, argi)

      if Bitwise.band(at, arg_type) == 0 do
        List.replace_at(found, 0, "invalid argument: " <> stringify(arg, 22) <> " (" <> typename(arg_type) <> " at position " <> Integer.to_string(1 + argi) <> ") is not of type: " <> typename(at) <> ".")
      else
        injector_args_loop(arg_types, args, argi + 1, numargs, List.replace_at(found, 1 + argi, arg))
      end
    end
  end

  def inject_child(child, store, inj) do
    cinj =
      if ig(inj, :prior) != nil do
        prior = ig(inj, :prior)

        if ig(prior, :prior) != nil do
          c = inj_child(ig(prior, :prior), ig(prior, :keyi), ig(prior, :keys))
          is_(c, :ival, child)
          setprop(ig(c, :parent), ig(prior, :key), child)
          c
        else
          c = inj_child(prior, ig(inj, :keyi), ig(inj, :keys))
          is_(c, :ival, child)
          setprop(ig(c, :parent), ig(inj, :key), child)
          c
        end
      else
        inj
      end

    inject(child, store, cinj)
    cinj
  end

  defp transform_format(inj, _v, _r, store) do
    slice(ig(inj, :keys), 0, 1, true)

    if ig(inj, :mode) != @m_val do
      nil
    else
      name = lookup_(ig(inj, :parent), 1)
      child = lookup_(ig(inj, :parent), 2)
      tkey = getelem(ig(inj, :path), -2)
      target = (fn -> t = getelem(ig(inj, :nodes), -2); if t == nil, do: getelem(ig(inj, :nodes), -1), else: t end).()
      cinj = inject_child(child, store, inj)
      resolved = ig(cinj, :ival)

      formatter =
        if Bitwise.band(@t_function, typify(name)) > 0 do
          fn k, v -> name.(dummy_inj(), v, js_string(k), nil) end
        else
          Map.get(formatter_tbl(), js_string(name))
        end

      if formatter == nil do
        push_err(inj, "$FORMAT: unknown format: " <> stringify(name) <> ".")
        nil
      else
        out = walk(resolved, after: fn k, v, _p, _path -> formatter.(k, v) end)
        setprop(target, tkey, out)
        out
      end
    end
  end

  defp transform_apply(inj, _v, _r, store) do
    if not check_placement(4, "APPLY", @t_list, inj) do
      nil
    else
      res = injector_args([@t_function, @t_any], slice(ig(inj, :parent), 1))
      err = getelem(res, 0)
      apply_fn = getelem(res, 1)
      child = if size(res) > 2, do: getelem(res, 2), else: nil

      if err != nil do
        push_err(inj, "$APPLY: " <> js_string(err))
        nil
      else
        tkey = getelem(ig(inj, :path), -2)
        target = (fn -> t = getelem(ig(inj, :nodes), -2); if t == nil, do: getelem(ig(inj, :nodes), -1), else: t end).()
        cinj = inject_child(child, store, inj)
        resolved = ig(cinj, :ival)
        out = apply_fn.(resolved, store, cinj)
        setprop(target, tkey, out)
        out
      end
    end
  end

  def transform(data, spec0, injdef \\ nil) do
    origspec = spec0
    spec = clone(spec0)
    extra = if injdef != nil, do: getprop(injdef, "extra"), else: nil
    collect = injdef != nil and getprop(injdef, "errs") != nil
    errs = if collect, do: getprop(injdef, "errs"), else: empty_list()
    extra_transforms = empty_map()
    extra_data = empty_map()

    if extra != nil do
      Enum.each(items_pairs(extra), fn {k, v} ->
        if String.starts_with?(k, @s_ds), do: setprop(extra_transforms, k, v), else: setprop(extra_data, k, v)
      end)
    end

    # Without extra data the clone is already a private copy, so no merge.
    data_clone =
      if isempty(extra_data),
        do: clone(data),
        else: merge(vlist_new([clone(extra_data), clone(data)]))

    store = empty_map()
    setprop(store, @s_dtop, data_clone)
    setprop(store, @s_dspec, fn _i, _v, _r, _s -> origspec end)
    setprop(store, "$BT", fn _i, _v, _r, _s -> @s_bt end)
    setprop(store, "$DS", fn _i, _v, _r, _s -> @s_ds end)
    setprop(store, "$WHEN", fn _i, _v, _r, _s -> "1970-01-01T00:00:00.000Z" end)
    setprop(store, "$DELETE", &transform_delete/4)
    setprop(store, "$COPY", &transform_copy/4)
    setprop(store, "$KEY", &transform_key/4)
    setprop(store, "$ANNO", &transform_anno/4)
    setprop(store, "$MERGE", &transform_merge/4)
    setprop(store, "$EACH", &transform_each/4)
    setprop(store, "$PACK", &transform_pack/4)
    setprop(store, "$REF", &transform_ref/4)
    setprop(store, "$FORMAT", &transform_format/4)
    setprop(store, "$APPLY", &transform_apply/4)
    Enum.each(items_pairs(extra_transforms), fn {k, v} -> setprop(store, k, v) end)
    setprop(store, @s_derrs, errs)

    idef = empty_map()
    if ismap(injdef), do: Enum.each(items_pairs(injdef), fn {k, v} -> setprop(idef, k, v) end)
    setprop(idef, "errs", errs)
    out = inject(spec, store, idef)
    if size(errs) > 0 and not collect, do: raise(Voxgig.Struct.Error, message: join(errs, " | "))
    out
  end

  # ---------------------------------------------------------------------------
  # validate
  # ---------------------------------------------------------------------------

  defp push_err(inj, msg), do: setprop(ig(inj, :errs), size(ig(inj, :errs)), msg)

  defp invalid_type_msg(path, needtype, vt, v, _whence) do
    novalue = v == nil or v == @noarg
    vs = if novalue, do: "no value", else: stringify(v)

    "Expected " <>
      (if size(path) > 1, do: "field " <> pathify(path, 1) <> " to be ", else: "") <>
      needtype <>
      ", but found " <>
      (if novalue, do: "", else: typename(vt) <> @s_viz) <>
      vs <> "."
  end

  defp validate_string(inj, _v, _r, _s) do
    out = lookup_(ig(inj, :dparent), ig(inj, :key))
    t = typify(out)

    cond do
      Bitwise.band(@t_string, t) == 0 -> push_err(inj, invalid_type_msg(ig(inj, :path), "string", t, out, "V1010")); keepnull_(inj, out)
      out == @s_mt -> push_err(inj, "Empty string at " <> pathify(ig(inj, :path), 1)); out
      true -> out
    end
  end

  defp validate_type(inj, _v, ref, _s) do
    tname = if is_binary(ref) and String.length(ref) > 1, do: String.downcase(String.slice(ref, 1, String.length(ref) - 1)), else: "any"
    idx = type_index(tname)
    typev0 = if idx >= 0, do: Bitwise.bsl(1, 31 - idx), else: 0
    typev = if tname == "nil", do: Bitwise.bor(typev0, @t_null), else: typev0
    dparent = ig(inj, :dparent)
    key = ig(inj, :key)
    out = lookup_(dparent, key)
    # With one nil, only the parent tells a missing field (no value) from a null one.
    t = typify(if out == nil and not holds_(dparent, key), do: @noarg, else: out)

    if Bitwise.band(t, typev) == 0 do
      push_err(inj, invalid_type_msg(ig(inj, :path), tname, t, out, "V1001"))
    end

    keepnull_(inj, out)
  end

  defp type_index(tname) do
    Enum.find_index(Tuple.to_list(@typename), fn x -> x == tname end) || -1
  end

  defp validate_any(inj, _v, _r, _s), do: keepnull_(inj, lookup_(ig(inj, :dparent), ig(inj, :key)))

  # A null the data holds comes back as @heldnull, which inj_setval writes:
  # it deletes the slot for nil, and a list would shift down.
  defp keepnull_(inj, out) do
    if out == nil and ig(inj, :mode) == @m_val and ig(inj, :full) == true and holds_(ig(inj, :dparent), ig(inj, :key)),
      do: @heldnull,
      else: out
  end

  defp validate_child(inj, _v, _r, _s) do
    parent = ig(inj, :parent)
    key = ig(inj, :key)
    path = ig(inj, :path)
    keys = ig(inj, :keys)

    cond do
      ig(inj, :mode) == @m_keypre ->
        childtm = getprop(parent, key)
        pkey = getelem(path, -2)
        tval = getprop(ig(inj, :dparent), pkey)

        cond do
          tval == nil ->
            Enum.each(keysof(empty_map()), fn ckey -> setprop(parent, ckey, clone(childtm)); setprop(keys, size(keys), ckey) end)
            delprop(parent, key)
            nil

          not ismap(tval) ->
            # validation reports the mismatch, once.
            nil

          true ->
            Enum.each(ownkeys_(inj, tval), fn ckey -> setprop(parent, ckey, clone(childtm)); setprop(keys, size(keys), ckey) end)
            delprop(parent, key)
            nil
        end

      ig(inj, :mode) == @m_val ->
        childtm = getprop(parent, 1)

        cond do
          not islist(parent) ->
            push_err(inj, "Invalid $CHILD as value")
            nil

          ig(inj, :dparent) == nil ->
            list_set_items(parent, [], [])
            nil

          not islist(ig(inj, :dparent)) ->
            is_(inj, :keyi, size(parent))
            ig(inj, :dparent)

          true ->
            Enum.each(items_pairs(ig(inj, :dparent)), fn {k, _} -> setprop(parent, k, clone(childtm)) end)
            n = size(ig(inj, :dparent))
            list_set_items(parent, Enum.take(list_items(parent), n), [])

            # NOTE: modifying inj! This extends the child value loop in inject
            # to cover every cloned child.
            Enum.each(size(keys)..(size(parent) - 1)//1, fn ckeyi ->
              setprop(keys, size(keys), strkey(ckeyi))
            end)

            # Restart the child value loop at the first element (the loop
            # increments keyi on resume) so that the first element is also
            # validated against the child template.
            is_(inj, :keyi, -1)

            # @skip leaves the cloned child template in place at the first
            # element so the resumed loop can validate it.
            @skip
        end

      true ->
        nil
    end
  end

  # The members a spec does not name: the map form is a key, the list form a
  # tuple's last item. Each places clones of its spec for the loop to check.
  defp validate_rest(inj, _v, _r, _s) do
    parent = ig(inj, :parent)
    keys = ig(inj, :keys)
    path = ig(inj, :path)
    prior = ig(inj, :prior)

    cond do
      ig(inj, :mode) == @m_keypre ->
        resttm = lookup_(parent, ig(inj, :key))
        tval = getprop(ig(inj, :dparent), getelem(path, -2))

        if ismap(tval) do
          Enum.each(ownkeys_(inj, tval), fn ckey ->
            if ckey not in list_items(keys) do
              setprop(parent, ckey, clone(resttm))
              setprop(keys, size(keys), ckey)
            end
          end)
        end

        inj_setval(inj, nil)
        nil

      ig(inj, :mode) != @m_val or prior == nil or not islist(ig(prior, :parent)) or ig(inj, :keyi) != 0 ->
        push_err(inj, restmsg_(slice(path, 1), " must be the last element of an array."))
        nil

      true ->
        is_(inj, :keyi, size(keys))
        is_(prior, :modify, nil)

        tuple = ig(prior, :parent)
        slot = listidx_(ig(prior, :key))
        dlist = ig(prior, :dparent)
        numitems = if islist(dlist), do: size(dlist), else: 0

        if numitems <= slot do
          inj_setval(inj, nil, 2)
        else
          resttm = lookup_(parent, 1)
          Enum.each(slot..(numitems - 1)//1, fn i -> setprop(tuple, i, clone(resttm)) end)
          pkeys = ig(prior, :keys)
          Enum.each(size(pkeys)..(numitems - 1)//1, fn i -> setprop(pkeys, size(pkeys), strkey(i)) end)
          is_(prior, :keyi, ig(prior, :keyi) - 1)
        end

        @skip
    end
  end

  defp restmsg_(path, problem), do: "The $REST validator at field " <> pathify(path) <> problem

  defp validate_exact(inj, _v, _r, _s) do
    if ig(inj, :mode) != @m_val do
      delprop(ig(inj, :parent), ig(inj, :key))
      nil
    else
      parent = ig(inj, :parent)

      if not islist(parent) or ig(inj, :keyi) != 0 do
        push_err(inj, "The $EXACT validator at field " <> pathify(ig(inj, :path), 1, 1) <> " must be the first element of an array.")
        nil
      else
        {cval, held} = slotval_(inj)
        is_(inj, :keyi, size(ig(inj, :keys)))

        # Replace [$EXACT, ...] with the data value; SKIP keeps inject off the detached list.
        slotset_(inj, cval, held)

        is_(inj, :path, slice(ig(inj, :path), 0, size(ig(inj, :path)) - 1))
        tvals = list_items(slice(parent, 1))

        cond do
          tvals == [] ->
            push_err(inj, "The $EXACT validator at field " <> pathify(ig(inj, :path), 1, 1) <> " must have at least one argument.")

          # An absent value equals no argument.
          held and Enum.any?(tvals, fn tv -> deepequal_(tv, cval) end) ->
            :ok

          true ->
            valdesc = Enum.map_join(tvals, ", ", &stringify/1)
            valdesc = Regex.replace(@r_transform_name, valdesc, fn _w, g1 -> String.downcase(g1) end)
            push_err(inj, invalid_type_msg(ig(inj, :path), (if size(ig(inj, :path)) > 1, do: "", else: "value ") <> "exactly equal to " <> (if length(tvals) == 1, do: "", else: "one of ") <> valdesc, typify(cval), cval, "V0110"))
        end

        @skip
      end
    end
  end

  # Count the specs that admit the value: ['`$NOF`', count, spec, ...], where
  # count is an integer, or a map holding min, max or both.
  defp validate_nof(inj, _v, _r, store), do: validatecount_(inj, store, "$NOF", true)

  # Every spec admits the value: ['`$ALL`', spec, ...].
  defp validate_all(inj, _v, _r, store), do: validatecount_(inj, store, "$ALL", false)

  # The counting list directives. Without a count, every spec has to admit.
  defp validatecount_(inj, store, name, counted) do
    parent = ig(inj, :parent)

    cond do
      ig(inj, :mode) != @m_val ->
        nil

      not islist(parent) or ig(inj, :keyi) != 0 ->
        push_err(inj, "The " <> name <> " validator at field " <> pathify(ig(inj, :path), 1, 1) <> " must be the first element of an array.")
        nil

      true ->
        {cval, held} = slotval_(inj)
        is_(inj, :keyi, size(ig(inj, :keys)))

        # Replace the directive's list with the data value. Each return is SKIP, so
        # that inject leaves the detached list alone and validates nothing in it.
        slotset_(inj, cval, held)

        is_(inj, :path, slice(ig(inj, :path), -1))
        count = if counted, do: lookup_(parent, 1), else: nil
        tvals = list_items(slice(parent, if(counted, do: 2, else: 1)))
        numtvals = length(tvals)
        field = "The " <> name <> " validator at field " <> pathify(ig(inj, :path), 1)

        if numtvals == 0 do
          push_err(inj, field <> (if counted, do: " must have a count and", else: " must have") <> " at least one argument.")
        else
          {lo, hi, countdesc} = if counted, do: nofcount_(count, numtvals), else: {numtvals, numtvals, "all"}

          if countdesc == nil do
            push_err(inj, field <> " has an invalid count: " <> stringify(count) <> ".")
          else
            admitted =
              tvals
              |> Enum.with_index()
              |> Enum.reduce_while(0, fn {tval, ti}, admitted ->
                left = numtvals - ti

                # Stop once the specs left cannot change the verdict.
                if hi < admitted or admitted + left < lo or (lo <= admitted and admitted + left <= hi) do
                  {:halt, admitted}
                else
                  {:cont, if(admits_(cval, held, tval, inj, store), do: admitted + 1, else: admitted)}
                end
              end)

            if admitted < lo or hi < admitted do
              valdesc = Enum.map_join(tvals, ", ", &stringify/1)
              valdesc = Regex.replace(@r_transform_name, valdesc, fn _w, g1 -> String.downcase(g1) end)
              push_err(inj, invalid_type_msg(ig(inj, :path), countdesc <> " of " <> valdesc, typify(cval), cval, "V0310"))
            end
          end
        end

        @skip
    end
  end

  # The value's length is within a bound: ['`$LEN`', bound, spec?], where the
  # bound is as for a $NOF count. A string's length is in code points.
  defp validate_len(inj, _v, _r, store), do: validatebound_(inj, store, "$LEN")

  # The value is a number within a bound: ['`$RANGE`', bound, spec?], where the
  # bound holds min or gt, max or lt, or one of each.
  defp validate_range(inj, _v, _r, store), do: validatebound_(inj, store, "$RANGE")

  defp validate_like(inj, _v, _r, store), do: validatebound_(inj, store, "$LIKE")

  # The bounding list directives: a bound or pattern, then at most one spec that also admits.
  defp validatebound_(inj, store, name) do
    parent = ig(inj, :parent)

    cond do
      ig(inj, :mode) != @m_val ->
        nil

      not islist(parent) or ig(inj, :keyi) != 0 ->
        push_err(inj, "The " <> name <> " validator at field " <> pathify(ig(inj, :path), 1, 1) <> " must be the first element of an array.")
        nil

      true ->
        {cval, held} = slotval_(inj)
        is_(inj, :keyi, size(ig(inj, :keys)))

        # As for the counting directives: SKIP keeps inject off the detached list.
        slotset_(inj, cval, held)

        is_(inj, :path, slice(ig(inj, :path), -1))
        field = "The " <> name <> " validator at field " <> pathify(ig(inj, :path), 1)
        nargs = size(parent) - 1
        islen = name == "$LEN"
        islike = name == "$LIKE"
        argname = if islike, do: "pattern", else: "bound"

        if nargs < 1 or nargs > 2 do
          push_err(inj, field <> " must have a " <> argname <> " and at most one spec.")
        else
          bound = lookup_(parent, 1)
          like = if islike, do: likere_(bound), else: nil
          likedesc = if like == nil, do: nil, else: "like /" <> bound <> "/"
          {lo, hi, desc} = if islen, do: lenbound_(bound), else: {0, 0, if(islike, do: likedesc, else: rangedesc_(bound))}
          ctype = typify(cval)
          needs = if islen, do: Bitwise.bor(Bitwise.bor(@t_string, @t_list), @t_map), else: if(islike, do: @t_string, else: @t_number)

          cond do
            desc == nil ->
              push_err(inj, field <> " has an invalid " <> argname <> ": " <> stringify(bound) <> ".")

            nargs == 2 and not admits_(cval, held, lookup_(parent, 2), inj, store) ->
              specdesc = Regex.replace(@r_transform_name, stringify(lookup_(parent, 2)), fn _w, g1 -> String.downcase(g1) end)
              push_err(inj, invalid_type_msg(ig(inj, :path), specdesc, ctype, cval, "V0410"))

            Bitwise.band(needs, ctype) == 0 ->
              needtype = if islen, do: "string, list or map", else: if(islike, do: "string", else: "number")
              push_err(inj, invalid_type_msg(ig(inj, :path), needtype, ctype, cval, "V0420"))

            not (if islen, do: inlen_(inj, cval, lo, hi), else: if(islike, do: re_test(like, cval), else: inrange_(bound, cval))) ->
              needtype = (if size(ig(inj, :path)) > 1, do: "", else: "value ") <> desc
              push_err(inj, invalid_type_msg(ig(inj, :path), needtype, ctype, cval, "V0430"))

            true ->
              :ok
          end
        end

        @skip
    end
  end

  # The bounds of a $LEN bound, with -1 for no maximum, and the words for it,
  # which are absent when the bound is invalid.
  defp lenbound_(bound) do
    case nofcount_(bound, -1) do
      {_, _, nil} ->
        {0, 0, nil}

      {lo, hi, _} ->
        words =
          cond do
            lo == hi -> num_to_string(lo)
            hi == -1 -> "at least " <> num_to_string(lo)
            lo == 0 -> "at most " <> num_to_string(hi)
            true -> num_to_string(lo) <> " to " <> num_to_string(hi)
          end

        {lo, hi, "of length " <> words}
    end
  end

  # String.length counts graphemes; a string's length here is in code points.
  defp inlen_(inj, val, lo, hi) do
    len =
      cond do
        is_binary(val) -> length(String.codepoints(val))
        ismap(val) -> length(ownkeys_(inj, val))
        true -> size(val)
      end

    lo <= len and (hi == -1 or len <= hi)
  end

  # A $LIKE pattern compiled by the port's own regex engine; absent unless it compiles.
  defp likere_(pattern) do
    if is_binary(pattern) do
      try do
        re_compile(pattern)
      rescue
        Regex.CompileError -> nil
      end
    end
  end

  # The words for a $RANGE bound, which are absent when the bound is invalid.
  defp rangedesc_(bound) do
    if ismap(bound) do
      min = lookup_(bound, "min")
      max = lookup_(bound, "max")
      gt = lookup_(bound, "gt")
      lt = lookup_(bound, "lt")
      lower = if min == nil, do: gt, else: min
      upper = if max == nil, do: lt, else: max
      isnum = fn n -> n == nil or Bitwise.band(@t_number, typify(n)) > 0 end

      valid =
        size(bound) > 0 and
          size(bound) == Enum.count([min, max, gt, lt], &(&1 != nil)) and
          (min == nil or gt == nil) and
          (max == nil or lt == nil) and
          isnum.(min) and isnum.(max) and isnum.(gt) and isnum.(lt) and
          (lower == nil or upper == nil or lower <= upper)

      if valid do
        lowerdesc =
          cond do
            min != nil -> "at least " <> stringify(min)
            gt != nil -> "greater than " <> stringify(gt)
            true -> nil
          end

        upperdesc =
          cond do
            max != nil -> "at most " <> stringify(max)
            lt != nil -> "less than " <> stringify(lt)
            true -> nil
          end

        [lowerdesc, upperdesc] |> Enum.reject(&is_nil/1) |> Enum.join(" and ")
      end
    end
  end

  # A number within a valid $RANGE bound.
  defp inrange_(bound, val) do
    min = lookup_(bound, "min")
    max = lookup_(bound, "max")
    gt = lookup_(bound, "gt")
    lt = lookup_(bound, "lt")
    (min == nil or min <= val) and (max == nil or val <= max) and (gt == nil or gt < val) and (lt == nil or val < lt)
  end

  # Every key of the data map is admitted by a spec: { '`$KEYS`': spec }.
  defp validate_keys(inj, _v, _r, store) do
    path = ig(inj, :path)

    if ig(inj, :mode) != @m_keypre do
      push_err(inj, keyonlymsg_("$KEYS", path))
      nil
    else
      keyspec = lookup_(ig(inj, :parent), ig(inj, :key))
      tval = getprop(ig(inj, :dparent), getelem(path, -2))

      if ismap(tval) do
        Enum.each(ownkeys_(inj, tval), fn ckey ->
          if not admits_(ckey, true, keyspec, inj, store) do
            push_err(inj, "Expected key " <> ckey <> " at field " <> pathify(path, 1, 1) <> " to match " <> specdesc_(keyspec) <> ".")
          end
        end)
      end

      inj_setval(inj, nil)
      nil
    end
  end

  # The unnamed keys a pattern finds: { '`$MATCH`': { pattern: spec, ... } }.
  # Each gets a clone of its pattern's spec, or of every one that finds it under $ALL.
  defp validate_match(inj, _v, _r, _s) do
    parent = ig(inj, :parent)
    keys = ig(inj, :keys)
    path = ig(inj, :path)

    if ig(inj, :mode) != @m_keypre do
      push_err(inj, keyonlymsg_("$MATCH", path))
      nil
    else
      matchtm = lookup_(parent, ig(inj, :key))
      tval = getprop(ig(inj, :dparent), getelem(path, -2))
      field = "The $MATCH validator at field " <> pathify(path, 1, 1)

      inj_setval(inj, nil)

      # Patterns name keys, so the map is closed even when they find none.
      is_(ig(inj, :prior), :named, true)

      if not ismap(matchtm) do
        push_err(inj, field <> " must be a map of patterns.")
      else
        pats = keysof(matchtm)
        likes = Enum.map(pats, fn pat -> {pat, likere_(pat)} end)

        case Enum.find(likes, fn {_, like} -> like == nil end) do
          {pat, _} ->
            push_err(inj, field <> " has an invalid pattern: " <> pat <> ".")

          nil ->
            if ismap(tval) do
              Enum.each(ownkeys_(inj, tval), fn ckey ->
                if ckey not in list_items(keys) do
                  found = for {pat, like} <- likes, re_test(like, ckey), do: clone(lookup_(matchtm, pat))

                  if found != [] do
                    setprop(parent, ckey, if(length(found) == 1, do: hd(found), else: vlist_new(["`$ALL`" | found])))
                    setprop(keys, size(keys), ckey)
                  end
                end
              end)
            end
        end
      end

      nil
    end
  end

  # Definitions a $REF can name, which the data is never matched against:
  # { '`$DEFS`': { name: spec, ... } }.
  defp validate_defs(inj, _v, _r, _s) do
    if ig(inj, :mode) != @m_keypre do
      push_err(inj, keyonlymsg_("$DEFS", ig(inj, :path)))
    else
      inj_setval(inj, nil)
    end

    nil
  end

  defp keyonlymsg_(name, path), do: "The " <> name <> " validator at field " <> pathify(path, 1) <> " must be a key of a map."

  # A spec as an error message shows it.
  defp specdesc_(spec), do: Regex.replace(@r_transform_name, stringify(spec), fn _w, g1 -> String.downcase(g1) end)

  # The number of a list's items that a spec admits is within a count:
  # ['`$CONTAINS`', count, spec], where the count is as for $NOF.
  defp validate_contains(inj, _v, _r, store), do: validateitems_(inj, store, "$CONTAINS")

  # No two of a list's items are equal: ['`$UNIQUE`']. With a key, no two of
  # its map items hold equal values there: ['`$UNIQUE`', key].
  defp validate_unique(inj, _v, _r, store), do: validateitems_(inj, store, "$UNIQUE")

  # The list directives that read a list's items.
  defp validateitems_(inj, store, name) do
    parent = ig(inj, :parent)

    cond do
      ig(inj, :mode) != @m_val ->
        nil

      not islist(parent) or ig(inj, :keyi) != 0 ->
        push_err(inj, "The " <> name <> " validator at field " <> pathify(ig(inj, :path), 1, 1) <> " must be the first element of an array.")
        nil

      true ->
        {cval, held} = slotval_(inj)
        is_(inj, :keyi, size(ig(inj, :keys)))

        # As for the counting directives: SKIP keeps inject off the detached list.
        slotset_(inj, cval, held)

        is_(inj, :path, slice(ig(inj, :path), -1))
        field = "The " <> name <> " validator at field " <> pathify(ig(inj, :path), 1)
        nargs = size(parent) - 1
        contains = name == "$CONTAINS"
        arg = lookup_(parent, 1)
        items = if islist(cval), do: list_items(cval), else: []
        numitems = length(items)
        {lo, hi, countdesc} = if contains, do: nofcount_(arg, numitems), else: {0, 0, @s_mt}
        validarg = if contains, do: countdesc != nil, else: nargs == 0 or (is_binary(arg) and arg != @s_mt)

        cond do
          if(contains, do: nargs != 2, else: nargs > 1) ->
            push_err(inj, field <> if(contains, do: " must have a count and one spec.", else: " must have at most one key."))

          not validarg ->
            push_err(inj, field <> " has an invalid " <> if(contains, do: "count", else: "key") <> ": " <> stringify(arg) <> ".")

          not islist(cval) ->
            push_err(inj, invalid_type_msg(ig(inj, :path), "list", typify(cval), cval, "V0510"))

          contains ->
            tval = lookup_(parent, 2)

            admitted =
              items
              |> Enum.with_index()
              |> Enum.reduce_while(0, fn {item, ii}, admitted ->
                left = numitems - ii

                # Stop once the items left cannot change the verdict.
                if hi < admitted or admitted + left < lo or (lo <= admitted and admitted + left <= hi) do
                  {:halt, admitted}
                else
                  {:cont, if(admits_(item, true, tval, inj, store), do: admitted + 1, else: admitted)}
                end
              end)

            if admitted < lo or hi < admitted do
              needtype = "a list containing " <> countdesc <> " of " <> specdesc_(tval)
              push_err(inj, invalid_type_msg(ig(inj, :path), needtype, typify(cval), cval, "V0520"))
            end

          true ->
            uniqueitems_(inj, items, if(nargs == 0, do: nil, else: arg))
        end

        @skip
    end
  end

  # The values to compare, and the item each came from. With a key, an item
  # that lacks it is not compared; a null it holds is.
  defp uniqueitems_(inj, items, ukey) do
    uvals =
      items
      |> Enum.with_index()
      |> Enum.flat_map(fn {item, ii} ->
        cond do
          ukey == nil ->
            [{item, ii}]

          not ismap(item) ->
            ipath = vlist_new(list_items(ig(inj, :path)) ++ [strkey(ii)])
            push_err(inj, invalid_type_msg(ipath, "map", typify(item), item, "V0610"))
            []

          holds_(item, ukey) ->
            [{lookup_(item, ukey), ii}]

          true ->
            []
        end
      end)

    dup =
      Enum.find_value(Enum.with_index(uvals), fn {{bval, bi}, bpos} ->
        Enum.find_value(Enum.take(uvals, bpos), fn {aval, ai} ->
          if deepequal_(aval, bval), do: {ai, bi, bval}
        end)
      end)

    case dup do
      {ai, bi, val} ->
        push_err(inj, "Expected unique " <> if(ukey == nil, do: "items", else: ukey) <> " at field " <> pathify(ig(inj, :path), 1) <>
          ", but " <> Integer.to_string(ai) <> " and " <> Integer.to_string(bi) <> " are both: " <> stringify(val) <> ".")

      nil ->
        :ok
    end
  end

  # The spec a condition picks: ['`$IF`', cond, then, else?], then when the
  # condition admits the value. The condition is read as a select query is.
  defp validate_if(inj, _v, _r, store) do
    parent = ig(inj, :parent)

    cond do
      ig(inj, :mode) != @m_val ->
        nil

      not islist(parent) or ig(inj, :keyi) != 0 ->
        push_err(inj, "The $IF validator at field " <> pathify(ig(inj, :path), 1, 1) <> " must be the first element of an array.")
        nil

      true ->
        {cval, held} = slotval_(inj)
        prior = ig(inj, :prior)
        nargs = size(parent) - 1
        is_(inj, :keyi, size(ig(inj, :keys)))

        if nargs < 2 or nargs > 3 do
          slotset_(inj, cval, held)
          push_err(inj, "The $IF validator at field " <> pathify(ig(inj, :path), 1, 1) <> " must have a condition, a spec, and at most one other spec.")
        else
          admitted = admitsquery_(cval, held, lookup_(parent, 1), inj, store)

          # Without an else, a value the condition refuses stands as it is.
          if not admitted and nargs == 2 do
            slotset_(inj, cval, held)
          else
            branch = clone(lookup_(parent, if(admitted, do: 2, else: 3)))

            # The branch takes this list's place and is validated there. Neither this
            # pass nor this element leaves a value for modify to check.
            is_(prior, :modify, nil)

            if ig(prior, :prior) == nil do
              # A root has no enclosing loop to inject the branch, so validate it here.
              tval = if held, do: cval, else: @noarg
              vstore = merge(vlist_new([empty_map(), store]), 1)
              setprop(vstore, @s_dtop, tval)
              out = validate(tval, branch, vmap_new([{"extra", vstore}, {"errs", ig(inj, :errs)}, {"meta", ig(inj, :meta)}]))
              if out == @noarg, do: inj_setval(inj, nil, 2), else: slotset_(inj, out, held)
            else
              inj_setval(inj, if(branch == nil, do: @heldnull, else: branch), 2)
              is_(prior, :keyi, ig(prior, :keyi) - 1)
            end
          end
        end

        @skip
    end
  end

  defp validation(pval, key, parent, inj) do
    if is_skip(pval) do
      :ok
    else
      exact = getprop(ig(inj, :meta), @s_bexact, false)
      cval = getprop(ig(inj, :dparent), key)
      exact_b = exact == true

      if not exact_b and cval == nil do
        :ok
      else
        ptype = typify(pval)

        # Skip only a whole command: any other text that holds a $ is compared.
        if Bitwise.band(@t_string, ptype) > 0 and
             Regex.match?(@r_command_full, js_string(pval)) do
          :ok
        else
          ctype = typify(cval)

          cond do
            ptype != ctype and pval != nil ->
              push_err(inj, invalid_type_msg(ig(inj, :path), typename(ptype), ctype, cval, "V0010"))

            ismap(cval) ->
              if not ismap(pval) do
                push_err(inj, invalid_type_msg(ig(inj, :path), typename(ptype), ctype, cval, "V0020"))
              else
                ckeys = ownkeys_(inj, cval)
                pkeys = keysof(pval)

                # Only a spec written as {} is open, even if named keys resolved away.
                if (pkeys != [] or ig(inj, :named)) and getprop(pval, @s_bopen) != true do
                  # Literal presence: the shape DECLARES ck even when its value
                  # is nil. Canonical uses `NONE === _lookup`; `lookup_` here
                  # returns nil for BOTH absent and present-nil, so testing
                  # `== nil` (Group A) would drop records with a nil field from
                  # an open ($AND) select. Test omap key presence instead.
                  badkeys =
                    Enum.filter(ckeys, fn ck ->
                      match?(:error, omap_get(map_pairs(pval), mapkey(ck)))
                    end)
                  if badkeys != [], do: push_err(inj, "Unexpected keys at field " <> pathify(ig(inj, :path), 1) <> @s_viz <> Enum.join(badkeys, ", "))
                else
                  merge(vlist_new([pval, cval]))
                  if isnode(pval), do: delprop(pval, @s_bopen)
                end
              end

            islist(cval) ->
              cond do
                not islist(pval) ->
                  push_err(inj, invalid_type_msg(ig(inj, :path), typename(ptype), ctype, cval, "V0030"))

                size(pval) > 0 ->
                  # Closed list, so reject items past the end of the shape.
                  badkeys = Enum.map(size(pval)..(size(cval) - 1)//1, &strkey/1)
                  if badkeys != [], do: push_err(inj, "Unexpected keys at field " <> pathify(ig(inj, :path), 1) <> @s_viz <> Enum.join(badkeys, ", "))

                true ->
                  # Empty spec list [] means list can be open (any items).
                  merge(vlist_new([pval, cval]))
              end

            exact_b ->
              if not deepequal_(cval, pval) do
                pathmsg = if size(ig(inj, :path)) > 1, do: "at field " <> pathify(ig(inj, :path), 1) <> ": ", else: ""
                push_err(inj, "Value " <> pathmsg <> js_string(cval) <> " should equal " <> js_string(pval) <> ".")
              end

            true ->
              setprop(parent, key, cval)
          end

          :ok
        end
      end
    end
  end

  defp validate_handler(inj, val, ref, store) do
    # Only a value's reference in backticks leads to metadata: a plain text is its own ref.
    isref = is_binary(ref) and ig(inj, :mode) == @m_val and ref != ig(inj, :ival)
    m = if isref, do: Regex.run(@r_meta_path, ref), else: nil

    case m do
      [_, _, g2, _] ->
        if g2 == "=", do: inj_setval(inj, vlist_new([@s_bexact, val])), else: inj_setval(inj, val)
        is_(inj, :keyi, -1)
        @skip

      _ ->
        inject_handler(inj, val, ref, store)
    end
  end

  def validate(data, spec, injdef \\ nil) do
    extra = getprop(injdef, "extra")
    collect = injdef != nil and getprop(injdef, "errs") != nil
    errs = if collect, do: getprop(injdef, "errs"), else: empty_list()
    base = empty_map()
    Enum.each(["$DELETE", "$COPY", "$KEY", "$META", "$MERGE", "$EACH", "$PACK"], fn k -> setprop(base, k, nil) end)
    setprop(base, "$STRING", check_string_())
    Enum.each(["$NUMBER", "$INTEGER", "$DECIMAL", "$BOOLEAN", "$NULL", "$NIL", "$MAP", "$LIST", "$FUNCTION", "$INSTANCE"], fn k -> setprop(base, k, check_type_()) end)
    setprop(base, "$ANY", &validate_any/4)
    setprop(base, "$CHILD", &validate_child/4)
    setprop(base, "$EXACT", &validate_exact/4)
    setprop(base, "$NOF", &validate_nof/4)
    setprop(base, "$ALL", &validate_all/4)
    setprop(base, "$LEN", &validate_len/4)
    setprop(base, "$RANGE", &validate_range/4)
    setprop(base, "$LIKE", &validate_like/4)
    setprop(base, "$REST", &validate_rest/4)
    setprop(base, "$KEYS", &validate_keys/4)
    setprop(base, "$MATCH", &validate_match/4)
    setprop(base, "$CONTAINS", &validate_contains/4)
    setprop(base, "$UNIQUE", &validate_unique/4)
    setprop(base, "$IF", &validate_if/4)
    setprop(base, "$DEFS", &validate_defs/4)
    store = merge(vlist_new([base, if(extra == nil, do: empty_map(), else: extra), vmap_new([{@s_derrs, errs}])]), 1)
    meta = getprop(injdef, "meta", empty_map())
    setprop(meta, @s_bexact, getprop(meta, @s_bexact, false))

    # A spec that names an unknown checker validates nothing.
    numerrs = size(errs)
    checknames_(spec, store, [], errs)

    out =
      if numerrs < size(errs) do
        clone(data)
      else
        idef = vmap_new([{"meta", meta}, {"extra", store}, {"modify", &validation/4}, {"handler", &validate_handler/4}, {"errs", errs}])
        transform(data, spec, idef)
      end

    if size(errs) > 0 and not collect, do: raise(Voxgig.Struct.Error, message: join(errs, " | "))
    out
  end

  # Names a validate spec may use besides its checkers: transform's that it keeps, and $OPEN.
  @validate_names ["$TOP", "$SPEC", "$BT", "$DS", "$WHEN", "$ANNO", "$REF", "$FORMAT", "$APPLY", "$OPEN"]

  # Report each checker the spec names that validate lacks, and each misplaced
  # $REST; $EXACT's arguments are literals. Last: spec is a list's last item.
  defp checknames_(spec, store, path, errs, last \\ false) do
    name = refname_(spec)
    head = if islist(spec), do: refname_(lookup_(spec, 0)), else: nil
    restkey = "`$REST`"

    cond do
      name != nil ->
        cond do
          unknownname_(name, store) ->
            setprop(errs, size(errs), "Unknown validator " <> name <> " at field " <> pathify(vlist_new(path)) <> ".")

          name == "$REST" ->
            setprop(errs, size(errs), restmsg_(vlist_new(path), " must be the last element of an array."))

          true ->
            :ok
        end

      head == "$EXACT" ->
        :ok

      head == "$REST" ->
        cond do
          last != true -> setprop(errs, size(errs), restmsg_(vlist_new(path), " must be the last element of an array."))
          size(spec) != 2 -> setprop(errs, size(errs), restmsg_(vlist_new(path), " must have exactly one spec."))
          true -> :ok
        end

        checknames_(lookup_(spec, 1), store, path ++ [1], errs)

      true ->
        if ismap(spec) and holds_(spec, "`$CHILD`") do
          if holds_(spec, restkey), do: setprop(errs, size(errs), restmsg_(vlist_new(path), " cannot be used with $CHILD."))

          if holds_(spec, "`$MATCH`"),
            do: setprop(errs, size(errs), "The $MATCH validator at field " <> pathify(vlist_new(path)) <> " cannot be used with $CHILD.")
        end

        lastkey = if islist(spec), do: strkey(size(spec) - 1), else: nil

        Enum.each(keysof(spec), fn key ->
          if ismap(spec) and key != restkey, do: checknames_(key, store, path, errs)
          checknames_(lookup_(spec, key), store, path ++ [key], errs, lastkey == key)
        end)
    end
  end

  # The name a whole-string reference gives, when it is a checker name in any case.
  defp refname_(val) do
    case if(is_binary(val), do: injectfull(val), else: nil) do
      [_, name] -> if Regex.match?(@r_checker_name, String.upcase(name)), do: name, else: nil
      _ -> nil
    end
  end

  # Unknown: undefined and upper case, or a defined name in another case. Null disables a name.
  defp unknownname_(name, store) do
    known = fn n -> n in @validate_names or lookup_(store, n) != nil end
    upper = String.upcase(name)
    not known.(name) and (upper == name or known.(upper))
  end

  # The data value at a list directive's slot, and whether the slot holds one.
  # The directive's own dparent was read with getprop, which reports a stored
  # null as absent, and with one nil only the slot can tell them apart.
  defp slotval_(inj) do
    prior = ig(inj, :prior)

    slot =
      if prior == nil do
        {ig(inj, :dparent), ig(inj, :dparent) != nil}
      else
        {lookup_(ig(prior, :dparent), ig(prior, :key)), holds_(ig(prior, :dparent), ig(prior, :key))}
      end

    # A trial hands an absent value down as noarg: the slot holds no value.
    if elem(slot, 0) == @noarg, do: {nil, false}, else: slot
  end

  # inj_setval deletes for nil, so a null the slot holds is set directly.
  defp slotset_(inj, cval, held) do
    if cval == nil and held do
      setprop(getelem(ig(inj, :nodes), -2), getelem(ig(inj, :path), -2), nil)
    else
      inj_setval(inj, cval, 2)
    end
  end

  # JSON equality: numbers by value, lists in order, maps by key in any order.
  defp deepequal_(a, b) do
    atype = typify(a)

    cond do
      a == b ->
        true

      atype != typify(b) or Bitwise.band(Bitwise.bor(@t_list, @t_map), atype) == 0 ->
        false

      true ->
        akeys = keysof(a)
        bkeys = keysof(b)

        length(akeys) == length(bkeys) and
          Enum.all?(Enum.zip(akeys, bkeys), fn {ak, bk} -> ak == bk and deepequal_(lookup_(a, ak), lookup_(b, bk)) end)
    end
  end

  # Every member val has is in out, unchanged. A member only out has is a
  # default the spec supplied, and is ignored. So is the tag of a tagged
  # record, which a closed spec passes over and does not give back.
  defp keeps_(val, out, tagged \\ false) do
    if Bitwise.band(Bitwise.bor(@t_list, @t_map), typify(val)) == 0 or islist(val) != islist(out) or not isnode(out) do
      deepequal_(val, out)
    else
      Enum.all?(keysof(val), fn k ->
        (tagged and k == @s_dkey) or (holds_(out, k) and keeps_(lookup_(val, k), lookup_(out, k)))
      end)
    end
  end

  # The types each name takes that a trial can check by itself.
  @namedtypes %{
    "`$STRING`" => @t_string,
    "`$NUMBER`" => @t_number,
    "`$INTEGER`" => @t_integer,
    "`$DECIMAL`" => @t_decimal,
    "`$BOOLEAN`" => @t_boolean,
    "`$NIL`" => Bitwise.bor(@t_noval, @t_null),
    "`$MAP`" => @t_map,
    "`$LIST`" => @t_list,
    "`$FUNCTION`" => @t_function,
    "`$INSTANCE`" => @t_instance
  }
  @plaintypes Enum.reduce([@t_string, @t_number, @t_boolean, @t_noval, @t_null], 0, &Bitwise.bor/2)

  # One place takes each checker, so that a store shows whether it holds it still.
  defp check_string_(), do: &validate_string/4
  defp check_type_(), do: &validate_type/4

  # The types a spec takes when it is one type name, else 0, which is also the
  # answer for a name the caller gave a checker.
  defp nametype_(spec, store) do
    namet = Map.get(@namedtypes, spec, 0)
    own = if spec == "`$STRING`", do: check_string_(), else: check_type_()
    if namet > 0 and lookup_(store, binary_part(spec, 1, byte_size(spec) - 2)) == own, do: namet, else: 0
  end

  # A spec admits a value when validating the value against it finds no error
  # and gives back the value as it is. Any output keeps an absent value, which
  # goes down as noarg so that the nested validation reads it as no value. A
  # type name needs no validation, but for a node and a function.
  defp admits_(val, held, spec, inj, store, meta \\ nil) do
    tval = if held, do: val, else: @noarg
    namet = nametype_(spec, store)
    valt = if namet > 0, do: typify(tval), else: 0

    cond do
      namet > 0 and Bitwise.band(namet, valt) == 0 ->
        false

      namet > 0 and Bitwise.band(@plaintypes, valt) > 0 ->
        tval != ""

      true ->
        terrs = empty_list()
        vstore = merge(vlist_new([empty_map(), store]), 1)
        setprop(vstore, @s_dtop, tval)
        vmeta = if meta == nil, do: ig(inj, :meta), else: meta
        out = validate(tval, spec, vmap_new([{"extra", vstore}, {"errs", terrs}, {"meta", vmeta}]))
        size(terrs) == 0 and (not held or keeps_(val, out, tagged_(vmeta, val)))
    end
  end

  # A condition admits a value as a select query would: its maps are open and
  # its literals are what the value has to equal.
  defp admitsquery_(val, held, cond, inj, store) do
    query = clone(cond)
    openquery_(query)
    meta = merge(vlist_new([empty_map(), ig(inj, :meta)]), 1)
    setprop(meta, @s_bexact, true)
    admits_(val, held, query, inj, store, meta)
  end

  # The keys of a data map that are its own. The $KEY that select tags a
  # record with is not one of the record's, though a query can still name it.
  defp ownkeys_(inj, val) do
    keys = keysof(val)
    if tagged_(ig(inj, :meta), val), do: Enum.reject(keys, &(&1 == @s_dkey)), else: keys
  end

  # A value is the record select tagged when it equals the one meta holds.
  # No part of a record equals the whole, so a map inside it never is.
  defp tagged_(meta, val) do
    record = getprop(meta, @s_bkey)
    record != nil and haskey(val, @s_dkey) and deepequal_(val, record)
  end

  # The bounds of a $NOF count, and the words for it, which are absent when
  # the count is invalid. Without a max, the bound is the number of specs.
  defp nofcount_(count, numtvals) do
    isnat = fn n -> Bitwise.band(@t_integer, typify(n)) > 0 and n >= 0 end

    if isnat.(count) do
      {count, count, if(count == 0, do: "none", else: "exactly " <> num_to_string(count))}
    else
      min = lookup_(count, "min")
      max = lookup_(count, "max")

      valid =
        ismap(count) and size(count) > 0 and
          size(count) == (if min == nil, do: 0, else: 1) + (if max == nil, do: 0, else: 1) and
          (min == nil or isnat.(min)) and
          (max == nil or isnat.(max)) and
          (min == nil or max == nil or min <= max)

      if valid do
        lo = if min == nil, do: 0, else: min
        hi = if max == nil, do: numtvals, else: max

        desc =
          cond do
            max == nil -> "at least " <> num_to_string(lo)
            hi == 0 -> "none"
            min == nil -> "at most " <> num_to_string(hi)
            lo == hi -> "exactly " <> num_to_string(lo)
            true -> num_to_string(lo) <> " to " <> num_to_string(hi)
          end

        {lo, hi, desc}
      else
        {0, 0, nil}
      end
    end
  end

  # ---------------------------------------------------------------------------
  # select
  # ---------------------------------------------------------------------------

  defp select_and(inj, _v, _r, store) do
    if ig(inj, :mode) == @m_keypre do
      terms = getprop(ig(inj, :parent), ig(inj, :key))
      ppath = slice(ig(inj, :path), -1)
      point = getpath(store, ppath)
      vstore = merge(vlist_new([empty_map(), store]), 1)
      setprop(vstore, @s_dtop, point)

      Enum.each(items_pairs(terms), fn {_, term} ->
        terrs = empty_list()
        validate(point, term, vmap_new([{"extra", vstore}, {"errs", terrs}, {"meta", ig(inj, :meta)}]))
        if size(terrs) != 0, do: push_err(inj, "AND:" <> pathify(ppath) <> "⨯" <> stringify(point) <> " fail:" <> stringify(terms))
      end)

      gkey = getelem(ig(inj, :path), -2)
      gp = getelem(ig(inj, :nodes), -2)
      setprop(gp, gkey, point)
    end

    nil
  end

  defp select_or(inj, _v, _r, store) do
    if ig(inj, :mode) == @m_keypre do
      terms = getprop(ig(inj, :parent), ig(inj, :key))
      ppath = slice(ig(inj, :path), -1)
      point = getpath(store, ppath)
      vstore = merge(vlist_new([empty_map(), store]), 1)
      setprop(vstore, @s_dtop, point)
      done = select_or_loop(inj, store, vstore, ppath, point, items_pairs(terms))
      if not done, do: push_err(inj, "OR:" <> pathify(ppath) <> "⨯" <> stringify(point) <> " fail:" <> stringify(terms))
    end

    nil
  end

  defp select_or_loop(_inj, _store, _vstore, _ppath, _point, []), do: false

  defp select_or_loop(inj, store, vstore, ppath, point, [{_, term} | rest]) do
    terrs = empty_list()
    validate(point, term, vmap_new([{"extra", vstore}, {"errs", terrs}, {"meta", ig(inj, :meta)}]))

    if size(terrs) == 0 do
      gkey = getelem(ig(inj, :path), -2)
      gp = getelem(ig(inj, :nodes), -2)
      setprop(gp, gkey, point)
      true
    else
      select_or_loop(inj, store, vstore, ppath, point, rest)
    end
  end

  defp select_not(inj, _v, _r, store) do
    if ig(inj, :mode) == @m_keypre do
      term = getprop(ig(inj, :parent), ig(inj, :key))
      ppath = slice(ig(inj, :path), -1)
      point = getpath(store, ppath)
      vstore = merge(vlist_new([empty_map(), store]), 1)
      setprop(vstore, @s_dtop, point)
      terrs = empty_list()
      validate(point, term, vmap_new([{"extra", vstore}, {"errs", terrs}, {"meta", ig(inj, :meta)}]))
      if size(terrs) == 0, do: push_err(inj, "NOT:" <> pathify(ppath) <> "⨯" <> stringify(point) <> " fail:" <> stringify(term))
      gkey = getelem(ig(inj, :path), -2)
      gp = getelem(ig(inj, :nodes), -2)
      setprop(gp, gkey, point)
    end

    nil
  end

  # Text beside text compares as text, anything else as numbers. A nil bound is 0.
  defp js_cmp(a, b, op) do
    {x, y} =
      cond do
        is_binary(a) and is_binary(b) -> {utf16(a), utf16(b)}
        b == nil -> {js_number(a), 0}
        true -> {js_number(a), js_number(b)}
      end

    case op do
      _ when x == nil or y == nil -> false
      :gt -> x > y
      :lt -> x < y
      :gte -> x >= y
      :lte -> x <= y
    end
  end

  # JavaScript compares text by its UTF-16 code units.
  defp utf16(text), do: :unicode.characters_to_binary(text, :utf8, {:utf16, :big})

  defp select_cmp(inj, v, ref, store) do
    cond do
      # The list form of $LIKE is validate's checker; the key form is this operator.
      ig(inj, :mode) == @m_val and ref == "$LIKE" ->
        validate_like(inj, v, ref, store)

      ig(inj, :mode) == @m_keypre ->
        term = getprop(ig(inj, :parent), ig(inj, :key))
        gkey = getelem(ig(inj, :path), -2)
        ppath = slice(ig(inj, :path), -1)
        point = getpath(store, ppath)

        pass =
          cond do
            ref == "$GT" -> js_cmp(point, term, :gt)
            ref == "$LT" -> js_cmp(point, term, :lt)
            ref == "$GTE" -> js_cmp(point, term, :gte)
            ref == "$LTE" -> js_cmp(point, term, :lte)
            ref == "$LIKE" -> is_binary(term) and Regex.match?(Regex.compile!(term), stringify(point))
            true -> false
          end

        if pass do
          gp = getelem(ig(inj, :nodes), -2)
          setprop(gp, gkey, point)
        else
          push_err(inj, "CMP: " <> pathify(ppath) <> "⨯" <> stringify(point) <> " fail:" <> js_string(ref) <> " " <> stringify(term))
        end

        nil

      true ->
        nil
    end
  end

  def select(children0, query) do
    if not isnode(children0) do
      empty_list()
    else
      children =
        if ismap(children0) do
          vlist_new(Enum.map(items_pairs(children0), fn {k, n} -> setprop(n, @s_dkey, k); n end))
        else
          vlist_new(
            list_items(children0)
            |> Enum.with_index()
            |> Enum.map(fn {n, i} -> if ismap(n), do: (setprop(n, @s_dkey, i); n), else: n end)
          )
        end

      results = empty_list()
      extra = empty_map()
      setprop(extra, "$AND", &select_and/4)
      setprop(extra, "$OR", &select_or/4)
      setprop(extra, "$NOT", &select_not/4)
      setprop(extra, "$GT", &select_cmp/4)
      setprop(extra, "$LT", &select_cmp/4)
      setprop(extra, "$GTE", &select_cmp/4)
      setprop(extra, "$LTE", &select_cmp/4)
      setprop(extra, "$LIKE", &select_cmp/4)
      q = clone(query)
      openquery_(q)

      meta = empty_map()
      setprop(meta, @s_bexact, true)

      Enum.each(list_items(children), fn child ->
        errs = empty_list()
        # The record whose $KEY is the tag, and no key of its own.
        setprop(meta, @s_bkey, child)
        idef = vmap_new([{"errs", errs}, {"meta", meta}, {"extra", extra}])
        validate(child, clone(q), idef)
        if size(errs) == 0, do: setprop(results, size(results), child)
      end)

      results
    end
  end

  # Open every map in a select query, so a child may hold keys the query does
  # not name, but leave a directive's literals as written: what $EXACT
  # compares, and the count or bound of $NOF, $LEN, $RANGE and $CONTAINS. The
  # maps $MATCH and $DEFS hold are not specs, though their members are.
  defp openquery_(q) do
    cond do
      ismap(q) ->
        setprop(q, @s_bopen, getprop(q, @s_bopen, true))

        Enum.each(items_pairs(q), fn {k, v} ->
          if k in ["`$MATCH`", "`$DEFS`"] and ismap(v),
            do: Enum.each(items_pairs(v), fn {_, hv} -> openquery_(hv) end),
            else: openquery_(v)
        end)

      islist(q) ->
        elems = list_items(q)
        head = List.first(elems)
        exact = head == @s_bexact
        bounded = head in ["`$NOF`", "`$LEN`", "`$RANGE`", "`$CONTAINS`"]

        elems
        |> Enum.with_index()
        |> Enum.each(fn {v, i} ->
          if i == 0 or not (exact or (bounded and i == 1)), do: openquery_(v)
        end)

      true ->
        nil
    end
  end

  # ---------------------------------------------------------------------------
  # condense
  # ---------------------------------------------------------------------------

  def iscondensed(val \\ nil), do: ismap(val) and condensedpairs_(map_pairs(val))

  # The version has to match, not merely be a number: a later format read with
  # this one's schema would decode wrongly without failing.
  defp condensedpairs_(pairs) do
    case List.keyfind(pairs, @s_condense, 0) do
      {_, v} when is_number(v) and v == @condense_version ->
        islist(pairval_(pairs, @s_condsym)) and islist(pairval_(pairs, @s_condnode)) and
          is_number(pairval_(pairs, @s_condroot))

      _ ->
        false
    end
  end

  defp pairval_(pairs, k) do
    case List.keyfind(pairs, k, 0) do
      {_, v} -> v
      nil -> nil
    end
  end

  def condense(val) do
    # UTF-8 byte order is code-point order, the order the format sorts symbols in.
    sym = val |> condensecollect_(MapSet.new()) |> Enum.sort()
    symid = sym |> Enum.with_index() |> Map.new()
    {root, {nodes, _, _}} = condensebuild_(val, symid, {[], 0, %{}})

    vmap_new([
      {@s_condense, @condense_version},
      {@s_condsym, vlist_new(sym)},
      {@s_condnode, vlist_new(nodes |> Enum.reverse() |> Enum.map(&vlist_new/1))},
      {@s_condroot, root}
    ])
  end

  defp condensecollect_(n, acc) do
    cond do
      ismap(n) -> Enum.reduce(map_pairs(n), acc, fn {k, v}, a -> condensecollect_(v, MapSet.put(a, k)) end)
      islist(n) -> Enum.reduce(list_items(n), acc, &condensecollect_/2)
      is_binary(n) -> MapSet.put(acc, n)
      true -> acc
    end
  end

  # Post-order, so a subtree is interned before its parent refers to it, and
  # map pairs in ascending symbol id, so that a lookup can bisect them.
  defp condensebuild_(n, symid, acc) do
    cond do
      ismap(n) ->
        {enc, acc} =
          map_pairs(n)
          |> Enum.sort_by(&elem(&1, 0))
          |> Enum.reduce({[], acc}, fn {k, v}, {enc, a} ->
            {vi, a} = condensebuild_(v, symid, a)
            {[vi, Map.fetch!(symid, k) | enc], a}
          end)

        condenseintern_([@condense_map | Enum.reverse(enc)], acc)

      islist(n) ->
        {enc, acc} =
          Enum.reduce(list_items(n), {[], acc}, fn v, {enc, a} ->
            {vi, a} = condensebuild_(v, symid, a)
            {[vi | enc], a}
          end)

        condenseintern_([@condense_list | Enum.reverse(enc)], acc)

      is_binary(n) ->
        condenseintern_([@condense_str, Map.fetch!(symid, n)], acc)

      is_number(n) ->
        condenseintern_([@condense_num, n], acc)

      n == true ->
        condenseintern_([@condense_true], acc)

      n == false ->
        condenseintern_([@condense_false], acc)

      true ->
        condenseintern_([@condense_null], acc)
    end
  end

  # An integral float keys as its integer, so 1 and 1.0 share one node.
  defp condenseintern_(enc, {nodes, count, seen} = acc) do
    key = Enum.map(enc, &condenseint_/1)

    case Map.fetch(seen, key) do
      {:ok, idx} -> {idx, acc}
      :error -> {count, {[enc | nodes], count + 1, Map.put(seen, key, count)}}
    end
  end

  defp condenseint_(n) when is_float(n), do: if(n == Float.floor(n), do: trunc(n), else: n)
  defp condenseint_(n), do: n

  defp condensefound_(idx), do: is_number(idx) and idx >= 0

  defp condensetuple_(cd, key) do
    v = lookup_(cd, key)
    if islist(v), do: List.to_tuple(list_items(v)), else: {}
  end

  defp condensesym_(syms, id) do
    i = condenseint_(id)
    if is_integer(i) and i >= 0 and i < tuple_size(syms), do: elem(syms, i)
  end

  # Node idx as a list of its encoding, or nil when there is no such node.
  defp condenseenc_(nodes, idx) do
    i = condenseint_(idx)

    if is_integer(i) and i >= 0 and i < tuple_size(nodes) do
      enc = elem(nodes, i)

      cond do
        islist(enc) -> list_items(enc)
        enc == nil -> nil
        true -> []
      end
    end
  end

  defp condensesymid_(syms, key, lo, hi) when lo <= hi do
    mid = div(lo + hi, 2)
    s = elem(syms, mid)

    cond do
      s == key -> mid
      s < key -> condensesymid_(syms, key, mid + 1, hi)
      true -> condensesymid_(syms, key, lo, mid - 1)
    end
  end

  defp condensesymid_(_syms, _key, _lo, _hi), do: -1

  defp condensepair_(enc, id, lo, hi) when lo <= hi do
    mid = div(lo + hi, 2)
    k = elem(enc, 1 + mid * 2)

    cond do
      k == id -> elem(enc, 2 + mid * 2)
      k < id -> condensepair_(enc, id, mid + 1, hi)
      true -> condensepair_(enc, id, lo, mid - 1)
    end
  end

  defp condensepair_(_enc, _id, _lo, _hi), do: -1

  defp condensechild_(_syms, _nodes, _idx, key) when not (is_binary(key) or is_number(key)), do: -1

  defp condensechild_(syms, nodes, idx, key) do
    case condenseenc_(nodes, idx) do
      [kind | _] = enc when kind == @condense_map ->
        case condensesymid_(syms, js_string(key), 0, tuple_size(syms) - 1) do
          -1 -> -1
          id -> condensepair_(List.to_tuple(enc), id, 0, div(length(enc) - 1, 2) - 1)
        end

      [kind | items] when kind == @condense_list ->
        i = listidx_(js_string(key)) || -1
        if i >= 0 and i < length(items), do: Enum.at(items, i), else: -1

      _ ->
        -1
    end
  end

  defp condenseparts_(path) do
    cond do
      islist(path) -> list_items(path)
      path == @s_mt or path == nil or path == @noarg -> []
      is_binary(path) -> String.split(path, ".")
      true -> [js_string(path)]
    end
  end

  defp condensewalk_(cd, idx, parts) do
    syms = condensetuple_(cd, @s_condsym)
    nodes = condensetuple_(cd, @s_condnode)

    Enum.reduce_while(parts, idx, fn part, at ->
      cond do
        is_number(at) and at < 0 -> {:halt, -1}
        part == @s_mt -> {:cont, at}
        true -> {:cont, condensechild_(syms, nodes, at, part)}
      end
    end)
  end

  # A fresh tree each call: no materialisation shares a container with another,
  # even where the condensed form shares the node.
  defp condensematerialise_(cd, idx) do
    if is_number(idx) and idx < 0 do
      nil
    else
      condenserebuild_(condensetuple_(cd, @s_condsym), condensetuple_(cd, @s_condnode), idx)
    end
  end

  defp condenserebuild_(syms, nodes, idx) do
    case condenseenc_(nodes, idx) do
      [kind | pairs] when kind == @condense_map ->
        pairs
        |> Enum.chunk_every(2)
        |> Enum.map(fn [k | v] -> {mapkey(condensesym_(syms, k)), condenserebuild_(syms, nodes, List.first(v))} end)
        |> vmap_new()

      [kind | items] when kind == @condense_list ->
        vlist_new(Enum.map(items, &condenserebuild_(syms, nodes, &1)))

      [kind | rest] when kind == @condense_str ->
        condensesym_(syms, List.first(rest))

      [kind | rest] when kind == @condense_num ->
        List.first(rest)

      [kind | _] when kind == @condense_true ->
        true

      [kind | _] when kind == @condense_false ->
        false

      _ ->
        nil
    end
  end

  def expand(cd) do
    if iscondensed(cd), do: condensematerialise_(cd, lookup_(cd, @s_condroot)), else: cd
  end

  defp condensekeys_(cd, idx) do
    case condenseenc_(condensetuple_(cd, @s_condnode), idx) do
      [kind | pairs] when kind == @condense_map ->
        syms = condensetuple_(cd, @s_condsym)
        pairs |> Enum.take_every(2) |> Enum.map(&condensesym_(syms, &1))

      [kind | items] when kind == @condense_list ->
        items |> Enum.with_index() |> Enum.map(fn {_, i} -> Integer.to_string(i) end)

      _ ->
        []
    end
  end

  defp condensesize_(cd, idx) do
    case condenseenc_(condensetuple_(cd, @s_condnode), idx) do
      [kind | pairs] when kind == @condense_map -> div(length(pairs), 2)
      [kind | items] when kind == @condense_list -> length(items)
      _ -> 0
    end
  end

  # A cursor, as a map of closures: get, keys, has and at take a path (nil for
  # none), the rest take nothing. ref() hands out ONE shared materialisation
  # per node, through a memo every view reached by at() shares; mutating it
  # changes what every other ref() of that node sees.
  def condenseview(cd, idx \\ nil, memo \\ nil) do
    start = if idx == nil, do: (if iscondensed(cd), do: lookup_(cd, @s_condroot), else: -1), else: idx
    refmemo = if memo == nil, do: empty_map(), else: memo
    resolve = fn path -> condensewalk_(cd, start, condenseparts_(path)) end

    %{
      get: fn path -> condensematerialise_(cd, resolve.(path)) end,
      keys: fn path -> condensekeys_(cd, resolve.(path)) end,
      has: fn path -> condensefound_(resolve.(path)) end,
      at: fn path -> condenseview(cd, resolve.(path), refmemo) end,
      value: fn -> condensematerialise_(cd, start) end,
      size: fn -> condensesize_(cd, start) end,
      exists: fn -> condensefound_(start) end,
      ref: fn ->
        k = js_string(start)
        if not holds_(refmemo, k), do: setprop(refmemo, k, condensematerialise_(cd, start))
        lookup_(refmemo, k)
      end
    }
  end

  # ---------------------------------------------------------------------------
  # builders
  # ---------------------------------------------------------------------------

  def jm(kv) do
    m = empty_map()
    n = length(kv)
    jm_loop(m, kv, n, 0)
    m
  end

  defp jm_loop(m, kv, n, i) do
    if i >= n do
      m
    else
      k0 = Enum.at(kv, i)
      k = cond do; k0 == nil -> "null"; is_binary(k0) -> k0; true -> stringify(k0) end
      # Written directly, as canonical's jm assigns: a builder never refuses a condensed shape.
      v = if i + 1 < n, do: Enum.at(kv, i + 1), else: nil
      map_set_pairs(m, omap_put(map_pairs(m), k, v), v)
      jm_loop(m, kv, n, i + 2)
    end
  end

  def jt(v), do: vlist_new(v)

  def tn(t), do: typename(t)
end

defmodule Voxgig.Struct.Error do
  defexception message: "struct error"
end
