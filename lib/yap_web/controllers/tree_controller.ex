defmodule YapWeb.TreeController do
  use YapWeb, :controller

  @files %{"passives.json" => :graph, "choices.json" => :choices, "skills.webp" => :skills}

  def show(conn, %{"revision" => revision, "file" => file}) do
    with true <- Regex.match?(~r/^[0-9a-f]{40}$/, revision),
         {:ok, field} <- Map.fetch(@files, file),
         body when is_binary(body) <- Yap.Trees.asset(revision, field) do
      conn
      |> put_resp_header("cache-control", "public, max-age=31536000, immutable")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> deliver(field, body)
    else
      _ -> send_resp(conn, 404, "Tree file unavailable")
    end
  end

  defp deliver(conn, :choices, body), do: conn |> put_resp_content_type("application/json") |> send_resp(200, body)

  defp deliver(conn, :graph, body) do
    conn = conn |> put_resp_content_type("application/json") |> put_resp_header("vary", "accept-encoding")

    if gzip?(conn) do
      conn |> put_resp_header("content-encoding", "gzip") |> send_resp(200, body)
    else
      send_resp(conn, 200, :zlib.gunzip(body))
    end
  end

  defp deliver(conn, _, body), do: conn |> put_resp_content_type("image/webp", nil) |> send_resp(200, body)

  defp gzip?(conn) do
    conn
    |> get_req_header("accept-encoding")
    |> Enum.flat_map(&Plug.Conn.Utils.list/1)
    |> Enum.any?(fn coding ->
      case String.split(String.downcase(coding), ";", parts: 2) do
        ["gzip"] -> true
        ["gzip", weight] -> not Regex.match?(~r/^\s*q\s*=\s*0(?:\.0*)?\s*$/, weight)
        _ -> false
      end
    end)
  end
end
