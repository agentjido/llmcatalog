defmodule PetalBoilerplate.CatalogSQLiteTest do
  use PetalBoilerplateWeb.ConnCase, async: false

  alias Exqlite.Sqlite3
  alias PetalBoilerplate.CatalogSQLite

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    on_exit(fn ->
      supervisor = PetalBoilerplate.Supervisor
      :ok = Supervisor.terminate_child(supervisor, CatalogSQLite)
      {:ok, _pid} = Supervisor.restart_child(supervisor, CatalogSQLite)
      File.rm_rf(dir)
    end)

    :ok
  end

  test "switches verified history and exact reads together and can roll back", %{
    conn: conn,
    tmp_dir: dir
  } do
    snapshot_id = PetalBoilerplate.CatalogArtifact.revision().snapshot_id
    {previous, previous_manifest} = fixture(dir, snapshot_id, "history-1")
    {candidate, candidate_manifest} = fixture(dir, snapshot_id, "history-2")

    assert :disabled = CatalogSQLite.exact("openai", "model/v1")
    assert :ok = CatalogSQLite.activate(previous, previous_manifest, :history)
    assert :disabled = CatalogSQLite.exact("openai", "model/v1")
    assert {:ok, [%{"event_id" => "history-1"}], _} = CatalogSQLite.recent(1)

    assert :ok = CatalogSQLite.activate(candidate, candidate_manifest, :history_and_exact)
    assert {:ok, %{"id" => "model/v1"}, ^snapshot_id} = CatalogSQLite.exact("openai", "model/v1")
    assert {:error, :not_found} = CatalogSQLite.exact("openai", "missing")

    assert {:ok, [%{"event_id" => "history-2"}], %{"to_snapshot_id" => ^snapshot_id}} =
             CatalogSQLite.timeline("openai", "archived", 10)

    exact_conn = get(conn, "/api/v1/models/openai/model/v1")
    assert get_resp_header(exact_conn, "api-version") == ["1"]
    assert get_resp_header(exact_conn, "x-robots-tag") == ["noindex"]

    assert %{
             "schema_version" => 1,
             "snapshot_id" => ^snapshot_id,
             "model" => %{"id" => "model/v1", "provider" => "openai", "retired" => true} = model
           } = json_response(exact_conn, 200)

    assert %{"components" => [%{"id" => "token.input"}]} = model["pricing"]
    refute Map.has_key?(model, "execution")

    assert %{"code" => "model_not_found"} =
             json_response(get(conn, "/api/v1/models/openai/archived"), 404)

    for route <- ["/api/v1/history/openai/archived", "/api/history/openai/archived"] do
      history_conn = get(conn, route)
      assert get_resp_header(history_conn, "api-version") == ["1"]

      assert %{
               "model_key" => "openai:archived",
               "events" => [%{"event_id" => "history-2"}],
               "meta" => %{"to_snapshot_id" => ^snapshot_id}
             } = json_response(history_conn, 200)
    end

    assert {:error, :catalog_digest_mismatch} =
             CatalogSQLite.activate(candidate, previous_manifest, :history_and_exact)

    assert {:ok, [%{"event_id" => "history-2"}], _} = CatalogSQLite.recent(1)
    assert :ok = CatalogSQLite.rollback()
    assert {:ok, [%{"event_id" => "history-1"}], _} = CatalogSQLite.recent(1)
    assert :disabled = CatalogSQLite.exact("openai", "model/v1")

    assert :ok = CatalogSQLite.rollback()
    assert {:ok, [%{"event_id" => "history-1"}], _} = CatalogSQLite.recent(1)

    assert %{"events" => [%{"event_id" => "history-1"}]} =
             json_response(get(conn, "/api/history/recent?limit=1"), 200)

    assert %{"code" => "model_not_found"} =
             json_response(get(conn, "/api/v1/models/openai/model/v1"), 404)
  end

  test "the first installed generation can roll back to the packaged CDB", %{tmp_dir: dir} do
    snapshot_id = PetalBoilerplate.CatalogArtifact.revision().snapshot_id
    {candidate, manifest} = fixture(dir, snapshot_id, "first-history")

    assert :ok = CatalogSQLite.activate(candidate, manifest, :history_and_exact)
    assert {:ok, %{"id" => "model/v1"}, ^snapshot_id} = CatalogSQLite.exact("openai", "model/v1")

    assert :ok = CatalogSQLite.rollback()
    assert :disabled = CatalogSQLite.exact("openai", "model/v1")
    assert :disabled = CatalogSQLite.recent(1)

    assert :ok = CatalogSQLite.rollback()
    assert :disabled = CatalogSQLite.recent(1)
  end

  test "rejects a file replaced between verification and opening", %{tmp_dir: dir} do
    snapshot_id = PetalBoilerplate.CatalogArtifact.revision().snapshot_id
    replacement_dir = Path.join(dir, "replacement")
    File.mkdir!(replacement_dir)

    {candidate, manifest} = fixture(dir, snapshot_id, "same-history")
    {replacement, _manifest} = fixture(replacement_dir, snapshot_id, "same-history")
    assert {:ok, db} = Sqlite3.open(replacement)
    assert :ok = Sqlite3.execute(db, "CREATE TABLE changed (id INTEGER)")
    assert :ok = Sqlite3.close(db)

    open_replacement = fn path, opts ->
      File.rename!(replacement, path)
      Sqlite3.open(path, opts)
    end

    assert {:error, :catalog_file_changed} =
             CatalogSQLite.open_verified(
               candidate,
               manifest,
               :history_and_exact,
               open_replacement
             )
  end

  test "falls back to the packaged CDB when the verified catalog changes", %{
    conn: conn,
    tmp_dir: dir
  } do
    key = {PetalBoilerplate.CatalogArtifact, :catalog}
    original = :persistent_term.get(key)
    snapshot_id = original.snapshot_id
    {candidate, manifest} = fixture(dir, snapshot_id, "filtered-check")

    assert :ok = CatalogSQLite.activate(candidate, manifest, :history_and_exact)
    assert {:ok, %{"id" => "model/v1"}, ^snapshot_id} = CatalogSQLite.exact("openai", "model/v1")

    try do
      :persistent_term.put(key, %{original | digest: "another-catalog"})
      assert :disabled = CatalogSQLite.exact("openai", "model/v1")

      assert %{"code" => "model_not_found"} =
               json_response(get(conn, "/api/v1/models/openai/model/v1"), 404)
    after
      :persistent_term.put(key, original)
    end
  end

  test "decodes malformed SQLite rows in the caller without crashing the server", %{tmp_dir: dir} do
    snapshot_id = PetalBoilerplate.CatalogArtifact.revision().snapshot_id
    path = Path.join(dir, "bad-json.sqlite")
    manifest = path <> ".manifest.json"
    assert {:ok, db} = Sqlite3.open(path)
    meta = Jason.encode!(%{to_snapshot_id: snapshot_id})

    assert :ok =
             Sqlite3.execute(db, """
             PRAGMA application_id = 1280068932;
             PRAGMA user_version = 1;
             CREATE TABLE catalog(schema_version, snapshot_id, history_id, history_meta);
             INSERT INTO catalog VALUES (1, '#{snapshot_id}', 'bad-json', '#{meta}');
             CREATE TABLE offers(provider, id, body);
             INSERT INTO offers VALUES ('openai', 'bad', '{not-json');
             CREATE TABLE events(id, lineage_key, captured_at, body);
             CREATE TABLE lineage(provider, id, lineage_key);
             """)

    assert :ok = Sqlite3.close(db)
    content = File.read!(path)

    File.write!(
      manifest,
      Jason.encode!(%{
        schema_version: 1,
        snapshot_id: snapshot_id,
        history_id: "bad-json",
        bytes: byte_size(content),
        sha256: Base.encode16(:crypto.hash(:sha256, content), case: :lower)
      })
    )

    pid = Process.whereis(CatalogSQLite)
    assert :ok = CatalogSQLite.activate(path, manifest, :history_and_exact)
    assert {:error, {:invalid_json, _}} = CatalogSQLite.exact("openai", "bad")
    assert Process.whereis(CatalogSQLite) == pid
    assert Process.alive?(pid)
  end

  defp fixture(dir, snapshot_id, generation) do
    path = Path.join(dir, generation <> ".sqlite")
    manifest = path <> ".manifest.json"
    assert {:ok, db} = Sqlite3.open(path)
    meta = Jason.encode!(%{to_snapshot_id: snapshot_id})

    assert :ok =
             Sqlite3.execute(db, """
             PRAGMA application_id = 1280068932;
             PRAGMA user_version = 1;
             CREATE TABLE catalog(schema_version, snapshot_id, history_id, history_meta);
             INSERT INTO catalog VALUES (1, '#{snapshot_id}', '#{generation}', '#{meta}');
             CREATE TABLE offers(provider, id, body);
             INSERT INTO offers VALUES ('openai', 'model/v1',
               '{"id":"model/v1","provider":"openai","retired":true,"execution":{},"pricing":{"components":[{"id":"token.input"}]}}');
             CREATE TABLE events(id, lineage_key, captured_at, body);
             INSERT INTO events VALUES ('#{generation}', 'openai:model/v1',
               '2026-12-04T10:00:00Z', '{"event_id":"#{generation}"}');
             CREATE TABLE lineage(provider, id, lineage_key);
             INSERT INTO lineage VALUES ('openai', 'archived', 'openai:model/v1');
             """)

    assert :ok = Sqlite3.close(db)
    content = File.read!(path)

    File.write!(
      manifest,
      Jason.encode!(%{
        schema_version: 1,
        snapshot_id: snapshot_id,
        history_id: generation,
        bytes: byte_size(content),
        sha256: Base.encode16(:crypto.hash(:sha256, content), case: :lower)
      })
    )

    {path, manifest}
  end
end
