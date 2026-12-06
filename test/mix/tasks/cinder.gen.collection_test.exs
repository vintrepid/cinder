# SPDX-FileCopyrightText: 2026 Vince Nibler
#
# SPDX-License-Identifier: MIT

defmodule Mix.Tasks.Cinder.Gen.CollectionTest do
  use ExUnit.Case, async: true
  import Igniter.Test
  alias Cinder.CollectionGenerator, as: Generator

  defmodule Product do
    @moduledoc false
    use Ash.Resource, domain: nil

    actions do
      defaults([:read])
    end

    attributes do
      uuid_primary_key(:id)
      attribute(:name, :string, public?: true)
    end

    def cinder_collection(:admin) do
      [
        id: "products",
        action: :read,
        sticky_toolbar: true,
        columns: [
          name: [label: "Product", sort: true, filter: true],
          more: [field: nil, label: "More"]
        ],
        filters: [name: [label: "Find"]]
      ]
    end
  end

  @template ~S"""
  <Layouts.app flash={@flash}>
    <p>Staff actions</p>
    <Cinder.collection resource={Other} id="other"><:col field="unrelated" sort /></Cinder.collection>
    <Cinder.collection id="products" query={@items} sticky_toolbar actor={@actor}>
      <:controls><button type="button" phx-click="export">Export results</button></:controls>
      <:col :let={p} field="name" label="Product" sort filter><.link href={url(p)}>{p.name}</.link></:col>
      <:col :let={p} label="More"><.more record={p} /></:col>
      <:filter field="name" label="Find" />
      <:row_detail :let={p}><.details record={p} /></:row_detail>
    </Cinder.collection>
    <footer>Existing footer</footer>
  </Layouts.app>
  """

  test "adopts a single table and preserves custom cells, controls, details and siblings on rerun" do
    assert {:ok, updated} =
             Generator.reconcile(@template, Product, profile: :admin, id: "products")

    assert updated =~
             ~S|<Cinder.collection resource={Other} id="other"><:col field="unrelated" sort /></Cinder.collection>|

    assert updated =~ ~S|<.link href={url(p)}>{p.name}</.link>|
    assert updated =~ ~S|<:row_detail :let={p}><.details record={p} /></:row_detail>|

    assert updated =~
             ~S|<:controls><button type="button" phx-click="export">Export results</button></:controls>|

    assert updated =~ ~S|<footer>Existing footer</footer>|
    assert updated =~ ~S|key={:more}|
    refute updated =~ "<:filter"
    refute updated =~ "sticky_toolbar"

    assert {:ok, ^updated} =
             Generator.reconcile(updated, Product, profile: :admin, id: "products")
  end

  test "differing behavior and duplicate table identities require a decision" do
    dynamic = String.replace(@template, "sticky_toolbar", "sticky_toolbar={@runtime_choice}")
    assert {:error, reason} = Generator.reconcile(dynamic, Product, profile: :admin)
    assert reason =~ "sticky_toolbar"

    assert {:error, reason} =
             Generator.reconcile(@template <> @template, Product, profile: :admin)

    assert reason =~ "Several"
  end

  test "the Mix task preserves existing code and becomes a no-op on replay" do
    path = "lib/test_web/live/products_live.ex"

    view =
      "defmodule TestWeb.ProductsLive do\n def private_helper, do: :keep\n def render(assigns) do\n   ~H\"\"\"\n#{@template}   \"\"\"\n end\nend\n"

    args = ["TestWeb.ProductsLive", inspect(Product), "--profile", "admin", "--id", "products"]

    first =
      test_project(files: %{path => view}) |> Igniter.compose_task("cinder.gen.collection", args)

    assert first.issues == []
    source = first.rewrite |> Rewrite.source!(path) |> Rewrite.Source.get(:content)
    assert source =~ "def private_helper"
    assert source =~ "Existing footer"
    assert source =~ "profile={:admin}"

    first
    |> apply_igniter!()
    |> Igniter.compose_task("cinder.gen.collection", args)
    |> assert_unchanged()
  end

  test "a new LiveView consumes a resource profile and restores scoped URL preferences" do
    first =
      test_project()
      |> Igniter.compose_task("cinder.gen.collection", [
        "TestWeb.NewLive",
        inspect(Product),
        "--profile",
        "admin"
      ])

    assert first.issues == []

    path =
      first.rewrite |> Rewrite.sources() |> Enum.find(&String.ends_with?(&1.path, "new_live.ex"))

    source = Rewrite.Source.get(path, :content)
    assert source =~ "profile={:admin}"
    assert source =~ "ResourceProfile.persistence("
    refute source =~ "sticky_toolbar"
  end

  test "first-time scaffolding puts table behavior on the local Ash resource" do
    resource_path = "lib/cinder/test/filter_record.ex"
    resource = File.read!("test/support/filter_record.ex")

    first =
      test_project(files: %{resource_path => resource})
      |> Igniter.compose_task("cinder.gen.collection", [
        "TestWeb.RecordsLive",
        "Cinder.Test.FilterRecord",
        "--profile",
        "staff",
        "--selectable"
      ])

    assert first.issues == []
    owner = first.rewrite |> Rewrite.source!(resource_path) |> Rewrite.Source.get(:content)
    assert owner =~ "def cinder_collection(:staff)"
    assert owner =~ "selectable: true"
    assert owner =~ "columns:"
    assert owner =~ "private?(true)"

    shell =
      first.rewrite
      |> Rewrite.sources()
      |> Enum.find(&String.ends_with?(&1.path, "records_live.ex"))
      |> Rewrite.Source.get(:content)

    assert shell =~ "profile={:staff}"
    refute shell =~ "selectable"
  end
end
