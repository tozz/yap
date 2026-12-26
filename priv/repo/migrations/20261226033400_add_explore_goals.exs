defmodule Yap.Repo.Migrations.AddExploreGoals do
  use Ecto.Migration

  def change do
    alter table(:builds) do
      add :explore_goals, :map, null: false, default: %{}
      add :goals_version, :bigint, null: false, default: 0
    end
  end
end
