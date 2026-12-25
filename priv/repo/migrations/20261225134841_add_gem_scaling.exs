defmodule Yap.Repo.Migrations.AddGemScaling do
  use Ecto.Migration

  def up do
    create table(:gem_scaling, primary_key: false) do
      add :revision,
          references(:gem_snapshots, column: :revision, type: :string, on_delete: :delete_all),
          primary_key: true

      add :gem, :string, primary_key: true
      add :data, :binary, null: false
    end

    flush()

    for revision <-
          ~w(0b5ccbb3023a3a0ca19f1a23bf42a339c0c6ca00 a81cb43314612d1f577f0ad08f413cc8a6f92f64) do
      file = Application.app_dir(:yap, "priv/gems/#{revision}-scaling.json.gz")
      data = file |> File.read!() |> :zlib.gunzip() |> JSON.decode!()

      rows =
        for {id, record} <- data do
          %{revision: revision, gem: id, data: record |> JSON.encode!() |> :zlib.gzip()}
        end

      repo().insert_all("gem_scaling", rows, log: false)
    end
  end

  def down, do: drop(table(:gem_scaling))
end
