# SPDX-FileCopyrightText: 2026 Cinder contributors <https://github.com/sevenseacat/cinder/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule Cinder.ResourceProfile do
  @moduledoc """
  Declares reusable collections on their Ash resource. Implement `cinder_collection/1`
  to name the read action, ordered columns, filter-only fields and table options.
  Pass that name to `<Cinder.collection profile={:staff} resource={Account}>`.

      @behaviour Cinder.ResourceProfile
      @impl true
      def cinder_collection(:staff) do
        [
          id: "accounts", action: :staff_list, persist_key: "staff-accounts",
          density: :compact, sticky_toolbar: true, show_filters: :toggle, search: true,
          page_size: [default: 25, options: [25, 50, 100]],
          columns: [name: [sort: true, filter: true], actions: [field: nil, label: "Actions"]],
          filters: [active: [type: :boolean]]
        ]
      end

  The resource supplies column order and behavior. The view may supply cell
  content with `<:col field="name" :let={record}>` or a display-only column
  with `<:col key={:actions} :let={record}>`. Other fields render their value.
  """
  @callback cinder_collection(atom()) :: keyword()

  @options ~w(action id persist_key page_size density sticky_toolbar show_filters search sort_mode query_opts default_filters initial_load pagination theme selectable columns filters)a

  @doc "Collection options that may be declared on the resource."
  def option_keys, do: @options

  @doc "Returns a named collection declaration from the resource."
  @spec fetch!(module(), atom()) :: keyword()
  def fetch!(resource, name) when is_atom(resource) and is_atom(name) do
    unless Code.ensure_loaded?(resource) and function_exported?(resource, :cinder_collection, 1) do
      raise ArgumentError,
            "#{inspect(resource)} must implement cinder_collection/1 for profile #{inspect(name)}"
    end

    config = resource.cinder_collection(name)

    unless Keyword.keyword?(config) and Keyword.has_key?(config, :columns) do
      raise ArgumentError,
            "#{inspect(resource)} collection #{inspect(name)} needs an ordered :columns declaration"
    end

    Keyword.validate!(config, @options)
  end

  @doc "Options for restoring the named collection through Cinder.UrlSync.handle_params/4."
  @spec persistence(module(), atom(), term()) :: keyword()
  def persistence(resource, name, actor) do
    resource
    |> fetch!(name)
    |> Keyword.take([:persist_key, :default_filters])
    |> Keyword.put(:persist_scope, actor)
  end

  @doc false
  def apply_to(%{profile: name} = assigns) when not is_nil(name) do
    query = assigns[:query]
    query_resource = if is_struct(query, Ash.Query), do: query.resource, else: query
    resource = assigns[:resource] || query_resource

    if query_resource && query_resource != resource do
      raise ArgumentError,
            "#{inspect(resource)} profile #{inspect(name)} cannot be applied to a query for #{inspect(query_resource)}"
    end

    profile = fetch!(resource, name)
    columns = declarations!(Keyword.fetch!(profile, :columns), :columns)
    filters = declarations!(Keyword.get(profile, :filters, []), :filters)
    overrides = Map.new(assigns[:col] || [], fn slot -> {slot_key!(slot), slot} end)
    known = Enum.map(columns, fn {key, opts} -> to_string(opts[:field] || key) end)

    if unknown = Enum.find(Map.keys(overrides), &(&1 not in known)) do
      raise ArgumentError,
            "column renderer #{inspect(unknown)} does not belong to #{inspect(resource)} profile #{inspect(name)}"
    end

    rendered =
      Enum.map(columns, fn {key, opts} ->
        field = Keyword.get(opts, :field, key)
        renderer = Map.get(overrides, to_string(field || key), %{})

        opts
        |> Map.new()
        |> Map.merge(Map.take(renderer, [:__slot__, :inner_block]))
        |> Map.put(:field, field && to_string(field))
      end)

    filter_slots =
      Enum.map(filters, fn {field, opts} ->
        opts |> Map.new() |> Map.put(:field, to_string(field))
      end)

    assigns
    |> Phoenix.Component.assign(Keyword.drop(profile, [:columns, :filters]))
    |> Phoenix.Component.assign(:resource, if(is_nil(query), do: resource))
    |> Phoenix.Component.assign(:col, rendered)
    |> Phoenix.Component.assign(:filter, filter_slots)
    |> Phoenix.Component.assign(:persist_scope, assigns[:persist_scope] || assigns[:actor])
  end

  def apply_to(assigns), do: assigns

  defp declarations!(entries, kind) do
    unless Keyword.keyword?(entries) and
             Enum.all?(entries, fn {_, opts} -> Keyword.keyword?(opts) end) and
             Keyword.keys(entries) == Enum.uniq(Keyword.keys(entries)) do
      raise ArgumentError,
            "collection #{kind} must be an ordered keyword list with unique keys and keyword options"
    end

    entries
  end

  defp slot_key!(%{key: key}) when is_atom(key) and not is_nil(key), do: Atom.to_string(key)
  defp slot_key!(%{field: field}) when is_binary(field), do: field
  defp slot_key!(_), do: raise(ArgumentError, "profile column renderers need a field or key")
end
