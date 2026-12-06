# SPDX-FileCopyrightText: 2026 Vince Nibler
#
# SPDX-License-Identifier: MIT

defmodule Cinder.Integration.ResourceProfileTest do
  use Cinder.ConnCase, async: false

  alias Cinder.TestLive.Fixture
  import Phoenix.ConnTest, only: [get: 2]

  import Phoenix.LiveViewTest,
    only: [
      live: 2,
      element: 2,
      render_click: 2,
      assert_patch: 1,
      has_element?: 2,
      has_element?: 3
    ]

  defmodule Domain do
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource(Cinder.Integration.ResourceProfileTest.Site)
    end
  end

  defmodule Site do
    use Ash.Resource, domain: Domain, data_layer: Ash.DataLayer.Ets
    @behaviour Cinder.ResourceProfile
    ets do
      private?(false)
    end

    attributes do
      uuid_primary_key(:id)
      attribute(:domain, :string, public?: true)
      attribute(:owner, :string, public?: true)
      attribute(:tracked, :boolean, public?: true)
    end

    actions do
      defaults([:read, create: [:domain, :owner, :tracked]])

      read :tracked do
        filter(expr(tracked == true))
      end
    end

    @impl true
    def cinder_collection(:inventory) do
      [
        action: :tracked,
        id: "sites",
        density: :compact,
        sticky_toolbar: true,
        show_filters: :toggle,
        search: true,
        persist_key: "sites",
        columns: [
          domain: [sort: true],
          owner: [sort: [cycle: [nil, :asc_nils_last, :desc_nils_last]]],
          extra: [field: nil, label: "Details"]
        ],
        filters: [tracked: [type: :boolean]]
      ]
    end
  end

  defp path do
    Fixture.register(fn assigns ->
      ~H"""
      <Cinder.collection resource={Site} profile={:inventory} url_state={@url_state}>
        <:col key={:extra} :let={site}><a href={"/sites/#{site.domain}"}>Detail</a></:col>
      </Cinder.collection>
      """
    end)
  end

  test "uses the profiled action, column order, compact controls and custom cell", %{conn: conn} do
    Ash.create!(Site, %{domain: "tracked.example", owner: "Acme", tracked: true})
    Ash.create!(Site, %{domain: "retired.example", tracked: false})
    {:ok, view, _} = live(conn, path())

    assert has_element?(
             view,
             "[data-key=container_class][data-density=compact] td:first-child",
             "tracked.example"
           )

    refute has_element?(view, "td", "retired.example")
    assert has_element?(view, "td:nth-child(2)", "Acme")
    assert has_element?(view, ~s(a[href="/sites/tracked.example"]), "Detail")
    assert has_element?(view, "#sites-filter-body.hidden")
    assert has_element?(view, ~s([data-key="table_toolbar_class"] input[name=search]))
    refute has_element?(view, "#sites-filter-body input[name=search]")

    assert [persist_key: "sites", persist_scope: :staff] |> Map.new() ==
             Site |> Cinder.ResourceProfile.persistence(:inventory, :staff) |> Map.new()
  end

  test "ordinary clicks replace sorts and Shift-click appends, cycles and removes in place after reload",
       %{conn: conn} do
    path = path()
    {:ok, view, _} = live(conn, path)
    assert click_sort(view, "domain") == %{"sort" => "domain"}
    assert click_sort(view, "owner", true) == %{"sort" => "domain,-+owner"}

    {:ok, reopened, _} =
      live(conn, path <> "?" <> URI.encode_query(%{"sort" => "domain,-+owner"}))

    assert click_sort(reopened, "owner", true) == %{"sort" => "domain,--owner"}
    assert click_sort(reopened, "owner", true) == %{"sort" => "domain"}
    assert click_sort(reopened, "owner", true) == %{"sort" => "domain,-+owner"}
    assert click_sort(reopened, "owner") == %{"sort" => "--owner"}
    assert click_sort(reopened, "owner") == %{}
    assert click_sort(reopened, "domain") == %{"sort" => "domain"}
    assert click_sort(reopened, "owner") == %{"sort" => "-+owner"}
  end

  defp click_sort(view, key, shift \\ false) do
    view
    |> element("[phx-click=toggle_sort][phx-value-key=#{key}]")
    |> render_click(%{"shiftKey" => shift})

    URI.decode_query(URI.parse(assert_patch(view)).query || "")
  end

  test "a scoped query's default sort can be cleared and stays cleared on reload", %{conn: conn} do
    path =
      Fixture.register(fn assigns ->
        ~H"""
        <Cinder.collection resource={Site} profile={:inventory}
          query={Ash.Query.sort(Site, domain: :asc)} url_state={@url_state} />
        """
      end)

    {:ok, view, _} = live(conn, path)
    assert click_sort(view, "domain") == %{"sort" => "-domain"}
    assert click_sort(view, "domain") == %{"sort" => ""}
    {:ok, reopened, _} = live(conn, path <> "?sort=")
    assert click_sort(reopened, "domain") == %{"sort" => "domain"}
  end
end
