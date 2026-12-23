defmodule YapWeb.HealthCheckController do
  use YapWeb, :controller

  def index(conn, _params) do
    json(conn, %{status: "ok"})
  end
end
