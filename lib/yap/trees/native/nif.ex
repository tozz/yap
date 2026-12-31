defmodule Yap.Trees.Native.NIF do
  @moduledoc false
  # Only this module is reloaded when the Rust library changes. In-flight
  # searches keep their Elixir code and can decline expired resources.
  use Rustler, otp_app: :yap, crate: :yap_graph

  # Rustler tracks its sources. Also rebuild if a partial cache restores
  # the BEAM files without their shared library.
  @extension if match?({:win32, _}, :os.type()), do: "dll", else: "so"
  @external_resource "priv/native/yap_graph.#{@extension}"

  def current(_graph), do: :erlang.nif_error(:nif_not_loaded)
  def graph(_rows, _radius), do: :erlang.nif_error(:nif_not_loaded)
  def allowed(_graph, _keys), do: :erlang.nif_error(:nif_not_loaded)
  def profile(_mask, _scores), do: :erlang.nif_error(:nif_not_loaded)
  def reachable(_graph, _roots, _nodes), do: :erlang.nif_error(:nif_not_loaded)
  def branches(_profile, _roots, _nodes, _limit), do: :erlang.nif_error(:nif_not_loaded)
end
