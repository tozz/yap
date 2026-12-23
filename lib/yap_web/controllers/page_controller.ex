defmodule YapWeb.PageController do
  use YapWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
