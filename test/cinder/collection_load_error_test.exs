defmodule Cinder.CollectionLoadErrorTest do
  use ExUnit.Case, async: false
  alias Cinder.LiveComponent

  setup do
    previous = Application.fetch_env(:cinder, :on_collection_load_error)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:cinder, :on_collection_load_error, value)
        :error -> Application.delete_env(:cinder, :on_collection_load_error)
      end
    end)

    :ok
  end

  def notify(message, resource, reason) do
    send(self(), {:reported, resource, reason})
    message <> " Support received a report."
  end

  def unavailable(_message, _resource, _reason), do: raise("unavailable")
  def render(assigns), do: assigns.error_message

  @tag capture_log: true
  test "load failure invokes the host once even across repeated renders" do
    Application.put_env(:cinder, :on_collection_load_error, {__MODULE__, :notify})

    {:noreply, failed} =
      LiveComponent.handle_async(:load_data, {:ok, {{:error, :offline}, nil}}, socket())

    assert_receive {:reported, __MODULE__, :offline}
    assert LiveComponent.render(failed.assigns) == "Please retry. Support received a report."
    assert LiveComponent.render(failed.assigns) == "Please retry. Support received a report."
    refute_received {:reported, _, _}
  end

  @tag capture_log: true
  test "a crashing or absent host reporter preserves the original message on exit" do
    for option <- [{__MODULE__, :unavailable}, nil] do
      Application.put_env(:cinder, :on_collection_load_error, option)
      {:noreply, failed} = LiveComponent.handle_async(:load_data, {:exit, :shutdown}, socket())
      assert LiveComponent.render(failed.assigns) == "Please retry."
    end
  end

  defp socket do
    %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        silent: false,
        query: __MODULE__,
        renderer: __MODULE__,
        error_message: "Please retry."
      }
    }
  end
end
