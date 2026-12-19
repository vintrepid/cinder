# SPDX-FileCopyrightText: 2026 Vince Nibler
#
# SPDX-License-Identifier: MIT

defmodule Cinder.CollectionGenerator do
  @moduledoc """
  Reconciles one HEEx collection with its resource declaration. The generator and
  linter use the same operation. Patches address parser locations, preserving
  unrelated tags, cell bodies, controls and surrounding source byte for byte.
  """

  @type result :: {:ok, String.t()} | {:error, String.t()}
  @tag "Cinder.collection"

  @spec reconcile(String.t(), module(), keyword()) :: result
  def reconcile(template, resource, options) do
    profile = Keyword.fetch!(options, :profile)

    config =
      Keyword.get_lazy(options, :profile_config, fn ->
        Cinder.ResourceProfile.fetch!(resource, profile)
      end)

    {:ok, %{nodes: nodes}} = parse!(template)

    targets =
      nodes |> descendants() |> Enum.filter(&matches?(&1, resource, profile, config, options))

    case targets do
      [target] ->
        edits = collection_edits(target, resource, profile, config, options)
        {:ok, apply_edits(template, edits)}

      [] ->
        insert_or_report(template, nodes, options[:insert])

      _ ->
        {:error, "Several Cinder collections match; choose a unique --id."}
    end
  rescue
    e in [ArgumentError, KeyError] -> {:error, Exception.message(e)}
  end

  defp insert_or_report(template, nodes, insertion) do
    outer = Enum.reject(nodes, &match?({:text, _, _}, &1))
    other_tables? = Enum.any?(descendants(nodes), fn tag -> elem(parts(tag), 0) == @tag end)

    with false <- other_tables?,
         true <- is_binary(insertion),
         [{:block, _, _, _, _, _, close}] <- outer do
      indent = String.duplicate(" ", close.column - 1)

      {:ok,
       apply_edits(template, [
         {at(close), at(close), "\n" <> indent <> "  " <> insertion <> "\n" <> indent}
       ])}
    else
      _ ->
        {:error,
         "No matching Cinder.collection in this template. Supply its literal --id or resource and profile."}
    end
  end

  defp parse!(template) do
    case Phoenix.LiveView.TagEngine.Parser.parse(template,
           tag_handler: Phoenix.LiveView.HTMLEngine,
           file: "nofile",
           skip_macro_components: true,
           prune_text_after_slots: false
         ) do
      {:ok, _} = result ->
        result

      {:error, line, column, reason} ->
        raise ArgumentError, "HEEx at #{line}:#{column}: #{reason}"
    end
  end

  defp descendants(nodes) do
    Enum.flat_map(nodes, fn
      {:block, _, _, _, children, _, _} = tag ->
        [tag | descendants(children)]

      {:self_close, _, _, _, _} = tag ->
        [tag]

      {:eex_block, _, branches, _} ->
        Enum.flat_map(branches, fn {children, _, _} -> descendants(children) end)

      _ ->
        []
    end)
  end

  defp parts({:block, _, name, attrs, children, meta, _}), do: {name, attrs, children, meta}
  defp parts({:self_close, _, name, attrs, meta}), do: {name, attrs, [], meta}

  defp matches?(tag, resource, profile, config, opts) do
    {name, attrs, _, _} = parts(tag)
    id = value(attrs, "id")
    alias_name = Keyword.get(opts, :resource_alias, resource |> Module.split() |> List.last())
    matches_resource = expr(attrs, "resource") in [inspect(resource), alias_name]
    requested_id = opts[:id] || config[:id]
    matches_profile = matches_resource && value(attrs, "profile") == {:ok, profile}

    name == @tag &&
      if requested_id,
        do:
          id == {:ok, requested_id} or
            (id == :absent and matches_profile and requested_id == config[:id]),
        else: matches_resource and value(attrs, "profile") in [:absent, {:ok, profile}]
  end

  defp collection_edits(tag, resource, profile, config, opts) do
    {_, attrs, children, _} = parts(tag)

    aliases = [
      inspect(resource),
      Keyword.get(opts, :resource_alias, resource |> Module.split() |> List.last())
    ]

    if has?(attrs, "resource") and expr(attrs, "resource") not in aliases,
      do: conflict!("resource")

    unless value(attrs, "profile") in [:absent, {:ok, profile}], do: conflict!("profile")

    add =
      [
        unless(has?(attrs, "resource"), do: "resource={#{inspect(resource)}}"),
        unless(has?(attrs, "profile"), do: "profile={#{inspect(profile)}}")
      ]
      |> Enum.reject(&is_nil/1)

    options = Keyword.drop(config, [:columns, :filters])
    owned = MapSet.new(Cinder.ResourceProfile.option_keys(), &to_string/1)
    owned_attrs = Enum.filter(attrs, fn {name, _, _} -> MapSet.member?(owned, name) end)
    assert_declared_attrs!(owned_attrs, options, [])
    root = remove_config(tag, options)
    slots = Enum.flat_map(children, &slot_edits(&1, config))
    root ++ add_attrs(tag, add) ++ slots ++ add_slots(tag, children, opts[:requested_slots] || [])
  end

  defp add_slots(tag, children, requested) do
    slots = for child <- children, elem(child, 0) in [:block, :self_close], do: parts(child)

    missing =
      for {name, key, expected, html} <- requested,
          not Enum.any?(slots, fn {slot, attrs, _, _} ->
            slot == name and value(attrs, key) == {:ok, expected}
          end),
          do: html

    case {missing, tag} do
      {[], _} ->
        []

      {_, {:block, _, _, _, _, _, close}} ->
        [{at(close), at(close), Enum.join(missing, "\n") <> "\n"}]

      {_, {:self_close, _, _, _, meta}} ->
        [
          {tag_end(meta), meta.inner_location,
           ">\n" <> Enum.join(missing, "\n") <> "\n</Cinder.collection>"}
        ]
    end
  end

  defp slot_edits(tag, config) when elem(tag, 0) in [:block, :self_close] do
    {name, attrs, _, _} = parts(tag)

    case name do
      "col" -> column_edits(tag, attrs, Keyword.fetch!(config, :columns))
      "filter" -> filter_edits(tag, attrs, Keyword.get(config, :filters, []))
      _ -> []
    end
  end

  defp slot_edits(_, _), do: []

  defp column_edits(tag, attrs, columns) do
    field = value(attrs, "field")
    key = value(attrs, "key")
    label = value(attrs, "label")

    matches =
      Enum.filter(columns, fn {k, opts} ->
        f = Keyword.get(opts, :field, k)

        if is_nil(f),
          do:
            key == {:ok, k} or
              (key == :absent and field == :absent and label == Keyword.fetch(opts, :label)),
          else: field == {:ok, to_string(f)}
      end)

    case matches do
      [{k, opts}] ->
        extra =
          if key == :absent and is_nil(Keyword.get(opts, :field, k)),
            do: ["key={#{inspect(k)}}"],
            else: []

        slot_opts = Keyword.drop(opts, [:field])
        assert_declared_attrs!(attrs, slot_opts, ~w(field key :let :if :for))
        remove_config(tag, slot_opts) ++ add_attrs(tag, extra)

      _ ->
        raise ArgumentError,
              "Column #{inspect(field)} / #{inspect(label)} needs an unambiguous resource declaration."
    end
  end

  defp filter_edits(tag, attrs, filters) do
    {_, _, _, meta} = parts(tag)

    with {:self_close, _, _, _, _} <- tag,
         {:ok, field} <- value(attrs, "field"),
         {_, opts} <- Enum.find(filters, fn {key, _} -> to_string(key) == field end) do
      assert_declared_attrs!(attrs, opts, ["field"])
      remove_config(tag, opts)
      [{at(meta), meta.inner_location, ""}]
    else
      _ ->
        raise ArgumentError,
              "Declare the filter-only field on the resource before migrating its slot."
    end
  end

  defp assert_declared_attrs!(attrs, config, keep) do
    declared = Enum.map(Keyword.keys(config), &Atom.to_string/1)

    Enum.each(attrs, fn {name, _, _} ->
      if name not in keep and name not in declared, do: conflict!(name)
    end)
  end

  # Keep literal bindings to the actor, query, URL state and presentation slots.
  # Only values proven equal to the owning resource declaration can be removed.
  defp remove_config(tag, config) do
    {_, attrs, _, meta} = parts(tag)
    stops = Enum.map(Enum.drop(attrs, 1), fn {_, _, pos} -> at(pos) end) ++ [tag_end(meta)]
    keyed = Map.new(config, fn {k, v} -> {to_string(k), v} end)

    for {{name, raw, pos}, stop} <- Enum.zip(attrs, stops), Map.has_key?(keyed, name) do
      unless literal(raw) == {:ok, keyed[name]}, do: conflict!(name)
      {at(pos), stop, ""}
    end
  end

  defp conflict!(name),
    do:
      raise(
        ArgumentError,
        "Review #{name}: the view value differs from the resource or is dynamic."
      )

  defp add_attrs(_, []), do: []

  defp add_attrs(tag, additions) do
    {_, _, _, meta} = parts(tag)
    pos = {meta.line, meta.column + 1 + String.length(meta.tag_name)}
    [{pos, pos, " " <> Enum.join(additions, " ")}]
  end

  defp tag_end(%{inner_location: {line, col}} = meta),
    do: {line, col - if(meta[:closing] == :self, do: 2, else: 1)}

  defp at(%{line: line, column: col}), do: {line, col}
  defp has?(attrs, name), do: List.keymember?(attrs, name, 0)

  defp expr(attrs, name) do
    case List.keyfind(attrs, name, 0) do
      {_, {:expr, v, _}, _} -> String.trim(v)
      _ -> nil
    end
  end

  defp value(attrs, key) do
    case List.keyfind(attrs, key, 0) do
      {_, raw, _} -> literal(raw)
      nil -> :absent
    end
  end

  defp literal(nil), do: {:ok, true}
  defp literal({:string, value, _}), do: {:ok, value}

  defp literal({:expr, source, _}) do
    case Code.string_to_quoted(source) do
      {:ok, ast} -> decode_literal(ast)
      _ -> :dynamic
    end
  end

  # Inspect literal data without expanding macros, loading structs or evaluating view code.
  defp decode_literal(value) when is_atom(value) or is_number(value) or is_binary(value),
    do: {:ok, value}

  defp decode_literal([]), do: {:ok, []}

  defp decode_literal([head | tail]) do
    with {:ok, first} <- decode_literal(head),
         {:ok, rest} <- decode_literal(tail),
         do: {:ok, [first | rest]}
  end

  defp decode_literal({key, value}) do
    with {:ok, k} <- decode_literal(key), {:ok, v} <- decode_literal(value), do: {:ok, {k, v}}
  end

  defp decode_literal({:%{}, _, pairs}) do
    with {:ok, values} <- decode_literal(pairs), do: {:ok, Map.new(values)}
  end

  defp decode_literal({:__aliases__, _, names}) do
    # This generator resolves module aliases in local project source.
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    if Enum.all?(names, &is_atom/1), do: {:ok, Module.concat(names)}, else: :dynamic
  end

  defp decode_literal(_), do: :dynamic

  defp apply_edits(template, edits) do
    patches =
      Enum.map(edits, fn {{l, c}, {el, ec}, text} ->
        Sourceror.Patch.new(
          %{start: [line: l, column: c], end: [line: el, column: ec]},
          text,
          false
        )
      end)

    Sourceror.patch_string(template, patches)
  end
end
