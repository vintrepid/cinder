# SPDX-FileCopyrightText: 2026 Vince Nibler
#
# SPDX-License-Identifier: MIT

if Code.ensure_loaded?(Igniter) do
  defmodule Mix.Tasks.Cinder.Gen.Collection do
    @shortdoc "Generate or reconcile a Cinder table from its Ash resource profile"
    @moduledoc """
    Generates a named `cinder_collection/1` declaration on a local Ash resource and
    a LiveView that consumes it. Existing tables retain custom cells, controls,
    actions, and surrounding content. Conflicting options are reported for review.

        mix cinder.gen.collection MyAppWeb.UsersLive MyApp.Accounts.User --profile staff --dry-run
        mix cinder.gen.collection MyAppWeb.UsersLive MyApp.Accounts.User --profile staff --yes
        mix cinder.gen.collection MyAppWeb.UsersLive MyApp.Accounts.User --profile staff --check

    Use `--id` for a specific existing table. `--action`, `--page-size`, `--theme`
    and `--selectable` configure the initial scaffold. `--bulk-actions` accepts
    comma-separated resource actions. `--detail-path /users/:ref` links through
    `Resource.url_ref/1`. `--route` prints a router hint. The default profile is
    `:default`. A profile already defined on the resource takes precedence.
    """
    use Igniter.Mix.Task
    alias Igniter.Project.Module, as: Modules
    alias Sourceror.Zipper
    alias Cinder.CollectionGenerator, as: Generator

    @impl Igniter.Mix.Task
    def info(_argv, _parent) do
      %Igniter.Mix.Task.Info{
        positional: [:live_view, :resource],
        schema: [
          profile: :string,
          id: :string,
          theme: :string,
          page_size: :integer,
          bulk_actions: :string,
          selectable: :boolean,
          detail_path: :string,
          route: :string,
          action: :string
        ]
      }
    end

    @impl Igniter.Mix.Task
    def igniter(igniter) do
      %{positional: %{live_view: view_arg, resource: resource_arg}, options: opts} = igniter.args
      view = Modules.parse(view_arg)
      resource = Modules.parse(resource_arg)

      unless Code.ensure_loaded?(resource) and Spark.Dsl.is?(resource, Ash.Resource),
        do:
          Mix.raise(
            "Compile the Ash resource #{inspect(resource)} before generating its collection."
          )

      # The local scaffolding CLI accepts names for new profiles.
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      name = Keyword.get(opts, :profile, "default") |> String.to_atom()
      {igniter, config} = profile(igniter, resource, name, opts)
      {template, slots} = collection(resource, name, config, opts)

      options =
        Keyword.merge(opts,
          profile: name,
          profile_config: config,
          insert: template,
          requested_slots: slots
        )

      {exists?, igniter} = Modules.module_exists(igniter, view)

      igniter =
        if exists? do
          update_view(igniter, view, resource, template, options)
        else
          Modules.create_module(igniter, view, view_body(view, resource, name, template))
        end

      if opts[:route],
        do:
          Igniter.add_notice(igniter, ~s(Add to your router: live "#{opts[:route]}", #{view_arg})),
        else: igniter
    end

    defp profile(igniter, resource, name, opts) do
      if config = existing_profile(resource, name) do
        {igniter, config}
      else
        id =
          opts[:id] ||
            (resource |> Module.split() |> List.last() |> Macro.underscore()) <> "-table"

        fields =
          resource
          |> Ash.Resource.Info.public_attributes()
          |> Enum.reject(&(&1.name in [:id, :inserted_at, :updated_at] or &1.sensitive?))

        columns = Enum.map(fields, &{&1.name, column_options(&1)})

        columns =
          if opts[:detail_path], do: [open: [field: nil, label: "Open"]] ++ columns, else: columns

        action =
          if opts[:action],
            do: String.to_existing_atom(opts[:action]),
            else: Ash.Resource.Info.primary_action!(resource, :read).name

        unless match?(%{type: :read}, Ash.Resource.Info.action(resource, action)),
          do: Mix.raise("Expected a read action, got #{inspect(action)}")

        config = [
          id: id,
          action: action,
          persist_key: id,
          density: :compact,
          sticky_toolbar: true,
          show_filters: :toggle,
          search: true,
          page_size: opts[:page_size] || [default: 25, options: [25, 50, 100]],
          columns: columns
        ]

        config = if opts[:theme], do: Keyword.put(config, :theme, opts[:theme]), else: config

        config =
          if opts[:selectable] || opts[:bulk_actions],
            do: Keyword.put(config, :selectable, true),
            else: config

        behaviour =
          unless function_exported?(resource, :cinder_collection, 1),
            do: "@behaviour Cinder.ResourceProfile\n@impl Cinder.ResourceProfile"

        code = """
        #{behaviour}
        def cinder_collection(#{inspect(name)}), do: #{inspect(config, limit: :infinity)}
        """

        case Modules.find_and_update_module(igniter, resource, fn zipper ->
               new =
                 if function_exported?(resource, :cinder_collection, 1) do
                   {:ok, clause} =
                     Igniter.Code.Function.move_to_def(zipper, :cinder_collection, 1, target: :at)

                   Igniter.Code.Common.add_code(clause, code, placement: :before)
                 else
                   Igniter.Code.Common.add_code(zipper, code)
                 end

               {:ok, new}
             end) do
          {:ok, updated} ->
            {updated, config}

          {:error, _} ->
            Mix.raise(
              "Declare cinder_collection(#{inspect(name)}) in the project that owns #{inspect(resource)} first."
            )
        end
      end
    end

    defp existing_profile(resource, name) do
      if function_exported?(resource, :cinder_collection, 1),
        do: Cinder.ResourceProfile.fetch!(resource, name)
    rescue
      error in FunctionClauseError ->
        if error.module == resource and error.function == :cinder_collection and error.arity == 1,
          do: nil,
          else: reraise(error, __STACKTRACE__)
    end

    defp column_options(attr) do
      sortable =
        attr.type in [
          Ash.Type.String,
          Ash.Type.Integer,
          Ash.Type.Decimal,
          Ash.Type.Boolean,
          Ash.Type.Atom,
          Ash.Type.Date,
          Ash.Type.UtcDatetime,
          Ash.Type.UtcDatetimeUsec
        ]

      Enum.reject([sort: sortable, filter: sortable], fn {_k, value} -> !value end)
    end

    defp collection(resource, profile, config, opts) do
      actions =
        String.split(opts[:bulk_actions] || "", ",", trim: true) |> Enum.map(&String.trim/1)

      bulk =
        Enum.map(actions, fn name ->
          action =
            Enum.find(Ash.Resource.Info.actions(resource), &(Atom.to_string(&1.name) == name))

          unless match?(%{type: t} when t in [:update, :destroy], action),
            do: Mix.raise("Unknown bulk update or destroy action #{name}")

          {"bulk_action", "action", action.name,
           ~s|<:bulk_action action={#{inspect(action.name)}} label="#{Phoenix.Naming.humanize(name)} ({count})" />|}
        end)

      detail =
        if path = opts[:detail_path] do
          unless match?({:ok, nil}, Keyword.fetch(config[:columns][:open] || [], :field)),
            do:
              Mix.raise("--detail-path requires an :open display column on the resource profile.")

          unless function_exported?(resource, :url_ref, 1) and String.starts_with?(path, "/") and
                   String.ends_with?(path, "/:ref"),
                 do:
                   Mix.raise(
                     "--detail-path requires /path/:ref and #{inspect(resource)}.url_ref/1"
                   )

          prefix = String.replace_suffix(path, ":ref", "")

          {"col", "key", :open,
           ~s|<:col key={:open} :let={record}><.link navigate={#{inspect(prefix)} <> #{inspect(resource)}.url_ref(record)}>Open</.link></:col>|}
        end

      slots = bulk ++ List.wrap(detail)

      if (actions != [] || opts[:selectable]) && !config[:selectable],
        do: Mix.raise("Declare selectable: true on the resource profile to enable selection.")

      attrs =
        ~s|resource={#{inspect(resource)}} profile={#{inspect(profile)}} actor={@current_user} url_state={@url_state}|

      markup =
        if slots == [],
          do: "<Cinder.collection #{attrs} />",
          else:
            "<Cinder.collection #{attrs}>\n#{Enum.map_join(slots, "\n", &elem(&1, 3))}\n</Cinder.collection>"

      {markup, slots}
    end

    defp update_view(igniter, view, resource, template, opts) do
      Modules.find_and_update_module!(igniter, view, fn zipper ->
        case Igniter.Code.Function.move_to_def(zipper, :render, 1) do
          :error -> {:ok, Igniter.Code.Common.add_code(zipper, render(template))}
          {:ok, body} -> update_render(body, resource, opts)
        end
      end)
    end

    defp update_render(body, resource, opts) do
      case Zipper.find(Zipper.zip(Zipper.node(body)), &match?({:sigil_H, _, _}, &1)) do
        nil ->
          {:error,
           "render/1 has no inline HEEx template. Apply the profile in its owning template."}

        local ->
          {:sigil_H, meta, [{:<<>>, str_meta, [template]}, modifiers]} = Zipper.node(local)

          case Generator.reconcile(template, resource, opts) do
            {:ok, ^template} ->
              {:ok, body}

            {:ok, changed} ->
              changed_sigil = {:sigil_H, meta, [{:<<>>, str_meta, [changed]}, modifiers]}
              new_body = local |> Zipper.replace(changed_sigil) |> Zipper.root()
              {:ok, Zipper.replace(body, new_body)}

            {:error, reason} ->
              {:error, reason}
          end
      end
    end

    defp render(template) do
      ~s|@impl true\ndef render(assigns) do\n  ~H\"\"\"\n  <Layouts.app flash={@flash} current_user={@current_user}>\n    #{template}\n  </Layouts.app>\n  \"\"\"\nend|
    end

    defp view_body(view, resource, name, template) do
      [base | _] = Module.split(view)
      web = if String.ends_with?(base, "Web"), do: base, else: base <> "Web"

      """
      use #{web}, :live_view
      use Cinder.UrlSync

      @impl true
      def handle_params(params, uri, socket) do
        opts = Cinder.ResourceProfile.persistence(#{inspect(resource)}, #{inspect(name)}, socket.assigns.current_user)
        {:noreply, Cinder.UrlSync.handle_params(params, uri, socket, opts)}
      end

      #{render(template)}
      """
    end
  end
end
