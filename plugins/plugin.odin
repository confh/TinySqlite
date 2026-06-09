package tiny_sqlite

import "base:runtime"

import "core:c"
import "core:c/libc"
import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:sync"

STATIC_SQLITE :: #config(STATIC_SQLITE, false)

when STATIC_SQLITE {
	when ODIN_OS == .Windows {
		foreign import sqlite "sqlite3_static.lib"
	} else {
		foreign import sqlite "libsqlite3_static.a"
	}
} else {
	when ODIN_OS == .Windows {
		foreign import sqlite "system:sqlite3.lib"
	} else {
		foreign import sqlite "system:sqlite3"
	}
}

SQLite3 :: struct {}
SQLite3_Stmt :: struct {}

foreign sqlite {
	sqlite3_open    :: proc "c" (filename: cstring, db: ^^SQLite3) -> c.int ---
	sqlite3_close   :: proc "c" (db: ^SQLite3) -> c.int ---
	sqlite3_errmsg  :: proc "c" (db: ^SQLite3) -> cstring ---
	sqlite3_free    :: proc "c" (p: rawptr) ---

	sqlite3_exec :: proc "c" (
		db: ^SQLite3,
		sql: cstring,
		cb: rawptr,
		user: rawptr,
		errmsg: ^cstring,
	) -> c.int ---

	sqlite3_prepare_v2 :: proc "c" (
		db: ^SQLite3,
		sql: cstring,
		n_byte: c.int,
		stmt: ^^SQLite3_Stmt,
		tail: ^cstring,
	) -> c.int ---

	sqlite3_bind_parameter_count :: proc "c" (stmt: ^SQLite3_Stmt) -> c.int ---
	sqlite3_bind_null            :: proc "c" (stmt: ^SQLite3_Stmt, index: c.int) -> c.int ---
	sqlite3_bind_int64           :: proc "c" (stmt: ^SQLite3_Stmt, index: c.int, value: i64) -> c.int ---
	sqlite3_bind_double          :: proc "c" (stmt: ^SQLite3_Stmt, index: c.int, value: f64) -> c.int ---
	sqlite3_bind_text            :: proc "c" (stmt: ^SQLite3_Stmt, index: c.int, value: cstring, n_byte: c.int, destructor: rawptr) -> c.int ---

	sqlite3_step     :: proc "c" (stmt: ^SQLite3_Stmt) -> c.int ---
	sqlite3_finalize :: proc "c" (stmt: ^SQLite3_Stmt) -> c.int ---

	sqlite3_column_count  :: proc "c" (stmt: ^SQLite3_Stmt) -> c.int ---
	sqlite3_column_name   :: proc "c" (stmt: ^SQLite3_Stmt, index: c.int) -> cstring ---
	sqlite3_column_type   :: proc "c" (stmt: ^SQLite3_Stmt, index: c.int) -> c.int ---
	sqlite3_column_int64  :: proc "c" (stmt: ^SQLite3_Stmt, index: c.int) -> i64 ---
	sqlite3_column_double :: proc "c" (stmt: ^SQLite3_Stmt, index: c.int) -> f64 ---
	sqlite3_column_text   :: proc "c" (stmt: ^SQLite3_Stmt, index: c.int) -> [^]u8 ---
	sqlite3_column_bytes  :: proc "c" (stmt: ^SQLite3_Stmt, index: c.int) -> c.int ---

	sqlite3_changes           :: proc "c" (db: ^SQLite3) -> c.int ---
	sqlite3_last_insert_rowid :: proc "c" (db: ^SQLite3) -> i64 ---
	sqlite3_busy_timeout      :: proc "c" (db: ^SQLite3, ms: c.int) -> c.int ---
}

SQLITE_OK      :: 0
SQLITE_ROW     :: 100
SQLITE_DONE    :: 101

SQLITE_INTEGER :: 1
SQLITE_FLOAT   :: 2
SQLITE_TEXT    :: 3
SQLITE_BLOB    :: 4
SQLITE_NULL    :: 5

Plugin_Request :: struct {
	method: string,
	args:   []SQLite_Arg,
}

SQLite_Arg :: struct {
	path:   string,
	db:     i64,
	sql:    string,
	params: []SQLite_Param,
	ms:     i64,
}

SQLite_Param :: struct {
	kind: string,
	s:    string,
	i:    i64,
	f:    f64,
	b:    bool,
}

dbs: map[i64]^SQLite3
next_db_id: i64 = 1
dbs_mutex: sync.Mutex

ensure_state :: proc() {
	if dbs == nil {
		dbs = make(map[i64]^SQLite3)
	}
}

free_request :: proc(req: ^Plugin_Request) {
	if req.args != nil {
		for i in 0..<len(req.args) {
			if req.args[i].params != nil {
				delete(req.args[i].params)
			}
		}

		delete(req.args)
	}
}

cstring_to_string :: proc(s: cstring) -> string {
	if s == nil {
		return ""
	}

	return string(s)
}

string_to_cstring_malloc :: proc(s: string) -> cstring {
	n := len(s)

	mem := libc.malloc(cast(c.size_t)(n + 1))
	if mem == nil {
		return nil
	}

	ptr := cast([^]u8)mem

	for i in 0..<n {
		ptr[i] = s[i]
	}

	ptr[n] = 0

	return cast(cstring)ptr
}

return_json :: proc(s: string) -> cstring {
	return string_to_cstring_malloc(s)
}

write_json_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')

	for i in 0..<len(s) {
		ch := s[i]

		switch ch {
		case '"':
			strings.write_string(b, "\\\"")
		case '\\':
			strings.write_string(b, "\\\\")
		case '\n':
			strings.write_string(b, "\\n")
		case '\r':
			strings.write_string(b, "\\r")
		case '\t':
			strings.write_string(b, "\\t")
		case:
			if ch < 0x20 {
				fmt.sbprintf(b, "\\u%04x", int(ch))
			} else {
				strings.write_byte(b, ch)
			}
		}
	}

	strings.write_byte(b, '"')
}

write_json_bytes :: proc(b: ^strings.Builder, ptr: [^]u8, n: int) {
	strings.write_byte(b, '"')

	if ptr != nil {
		for i in 0..<n {
			ch := ptr[i]

			switch ch {
			case '"':
				strings.write_string(b, "\\\"")
			case '\\':
				strings.write_string(b, "\\\\")
			case '\n':
				strings.write_string(b, "\\n")
			case '\r':
				strings.write_string(b, "\\r")
			case '\t':
				strings.write_string(b, "\\t")
			case:
				if ch < 0x20 {
					fmt.sbprintf(b, "\\u%04x", int(ch))
				} else {
					strings.write_byte(b, ch)
				}
			}
		}
	}

	strings.write_byte(b, '"')
}

plugin_error :: proc(kind: string, message: string) -> cstring {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)

	strings.write_string(&b, `{"error":{"kind":`)
	write_json_string(&b, kind)
	strings.write_string(&b, `,"message":`)
	write_json_string(&b, message)
	strings.write_string(&b, `}}`)

	return return_json(strings.to_string(b))
}

success_empty :: proc() -> cstring {
	return return_json(`{"success":true}`)
}

get_db :: proc(id: i64) -> (^SQLite3, bool) {
	db, ok := dbs[id]

	if !ok || db == nil {
		return nil, false
	}

	return db, true
}

sqlite_error :: proc(db: ^SQLite3, kind: string, prefix: string) -> cstring {
	msg := cstring_to_string(sqlite3_errmsg(db))

	b := strings.builder_make()
	defer strings.builder_destroy(&b)

	strings.write_string(&b, prefix)
	strings.write_string(&b, ": ")
	strings.write_string(&b, msg)

	return plugin_error(kind, strings.to_string(b))
}

exec_raw :: proc(db: ^SQLite3, sql: string) -> cstring {
	sql_c := string_to_cstring_malloc(sql)
	if sql_c == nil {
		return plugin_error("MemoryError", "failed to allocate raw sql string")
	}
	defer libc.free(cast(rawptr)sql_c)

	err_msg: cstring
	rc := sqlite3_exec(db, sql_c, nil, nil, &err_msg)

	if rc != SQLITE_OK {
		msg := cstring_to_string(err_msg)

		if err_msg != nil {
			sqlite3_free(cast(rawptr)err_msg)
		}

		return plugin_error("SQLiteExecError", msg)
	}

	return nil
}

prepare_statement :: proc(db: ^SQLite3, sql: string) -> (^SQLite3_Stmt, cstring) {
	if sql == "" {
		return nil, plugin_error("ValidationError", "missing sql")
	}

	sql_c := string_to_cstring_malloc(sql)
	if sql_c == nil {
		return nil, plugin_error("MemoryError", "failed to allocate sql string")
	}
	defer libc.free(cast(rawptr)sql_c)

	stmt: ^SQLite3_Stmt
	rc := sqlite3_prepare_v2(db, sql_c, -1, &stmt, nil)

	if rc != SQLITE_OK {
		return nil, sqlite_error(db, "SQLitePrepareError", "sqlite prepare failed")
	}

	return stmt, nil
}

free_owned_texts :: proc(texts: ^[dynamic]cstring) {
	for t in texts^ {
		if t != nil {
			libc.free(cast(rawptr)t)
		}
	}

	delete(texts^)
}

bind_params :: proc(db: ^SQLite3, stmt: ^SQLite3_Stmt, params: []SQLite_Param, owned_texts: ^[dynamic]cstring) -> cstring {
	expected := int(sqlite3_bind_parameter_count(stmt))

	if expected != len(params) {
		b := strings.builder_make()
		defer strings.builder_destroy(&b)

		strings.write_string(&b, "expected ")
		fmt.sbprintf(&b, "%d", expected)
		strings.write_string(&b, " params, got ")
		fmt.sbprintf(&b, "%d", len(params))

		return plugin_error("ValidationError", strings.to_string(b))
	}

	for i in 0..<len(params) {
		p := params[i]
		index := c.int(i + 1)

		rc: c.int

		switch p.kind {
		case "null":
			rc = sqlite3_bind_null(stmt, index)

		case "int", "integer":
			rc = sqlite3_bind_int64(stmt, index, p.i)

		case "float", "number":
			rc = sqlite3_bind_double(stmt, index, p.f)

		case "bool", "boolean":
			if p.b {
				rc = sqlite3_bind_int64(stmt, index, 1)
			} else {
				rc = sqlite3_bind_int64(stmt, index, 0)
			}

		case "text", "string":
			text_c := string_to_cstring_malloc(p.s)
			if text_c == nil {
				return plugin_error("MemoryError", "failed to allocate text param")
			}

			append(owned_texts, text_c)

			// destructor nil means SQLite uses the pointer during statement lifetime.
			// We keep text_c alive until after sqlite3_finalize.
			rc = sqlite3_bind_text(stmt, index, text_c, -1, nil)

		case:
			return plugin_error("ValidationError", "unknown param kind")
		}

		if rc != SQLITE_OK {
			return sqlite_error(db, "SQLiteBindError", "sqlite bind failed")
		}
	}

	return nil
}

write_column_value :: proc(b: ^strings.Builder, stmt: ^SQLite3_Stmt, col: int) {
	col_index := c.int(col)
	col_type := int(sqlite3_column_type(stmt, col_index))

	switch col_type {
	case SQLITE_INTEGER:
		fmt.sbprintf(b, "%d", sqlite3_column_int64(stmt, col_index))

	case SQLITE_FLOAT:
		fmt.sbprintf(b, "%g", sqlite3_column_double(stmt, col_index))

	case SQLITE_TEXT:
		ptr := sqlite3_column_text(stmt, col_index)
		n := int(sqlite3_column_bytes(stmt, col_index))
		write_json_bytes(b, ptr, n)

	case SQLITE_NULL:
		strings.write_string(b, "null")

	case SQLITE_BLOB:
		// Blob support should be added later with base64.
		// Returning null is safer than returning corrupt JSON.
		strings.write_string(b, "null")

	case:
		strings.write_string(b, "null")
	}
}

handle_open :: proc(arg: SQLite_Arg) -> cstring {
	if arg.path == "" {
		return plugin_error("ValidationError", "missing path")
	}

	path_c := string_to_cstring_malloc(arg.path)
	if path_c == nil {
		return plugin_error("MemoryError", "failed to allocate path string")
	}
	defer libc.free(cast(rawptr)path_c)

	db: ^SQLite3
	rc := sqlite3_open(path_c, &db)

	if rc != SQLITE_OK {
		if db != nil {
			out := sqlite_error(db, "SQLiteOpenError", "sqlite open failed")
			sqlite3_close(db)
			return out
		}

		return plugin_error("SQLiteOpenError", "sqlite open failed")
	}

	sqlite3_busy_timeout(db, 5000)

	foreign_keys_err := exec_raw(db, "PRAGMA foreign_keys = ON")
	if foreign_keys_err != nil {
		sqlite3_close(db)
		return foreign_keys_err
	}

	id := next_db_id
	next_db_id += 1

	dbs[id] = db

	b := strings.builder_make()
	defer strings.builder_destroy(&b)

	strings.write_string(&b, `{"db":`)
	fmt.sbprintf(&b, "%d", id)
	strings.write_byte(&b, '}')

	return return_json(strings.to_string(b))
}

handle_close :: proc(arg: SQLite_Arg) -> cstring {
	db, ok := get_db(arg.db)
	if !ok {
		return plugin_error("ValidationError", "invalid db handle")
	}

	sqlite3_close(db)
	delete_key(&dbs, arg.db)

	return success_empty()
}

handle_exec :: proc(arg: SQLite_Arg) -> cstring {
	db, ok := get_db(arg.db)
	if !ok {
		return plugin_error("ValidationError", "invalid db handle")
	}

	stmt, prep_error := prepare_statement(db, arg.sql)
	if prep_error != nil {
		return prep_error
	}
	defer sqlite3_finalize(stmt)

	owned_texts := make([dynamic]cstring)
	defer free_owned_texts(&owned_texts)

	bind_error := bind_params(db, stmt, arg.params, &owned_texts)
	if bind_error != nil {
		return bind_error
	}

	for {
		rc := sqlite3_step(stmt)

		if rc == SQLITE_DONE {
			break
		}

		if rc == SQLITE_ROW {
			continue
		}

		return sqlite_error(db, "SQLiteStepError", "sqlite step failed")
	}

	b := strings.builder_make()
	defer strings.builder_destroy(&b)

	strings.write_string(&b, `{"success":true,"changes":`)
	fmt.sbprintf(&b, "%d", sqlite3_changes(db))
	strings.write_string(&b, `,"lastInsertId":`)
	fmt.sbprintf(&b, "%d", sqlite3_last_insert_rowid(db))
	strings.write_byte(&b, '}')

	return return_json(strings.to_string(b))
}

handle_query :: proc(arg: SQLite_Arg) -> cstring {
	db, ok := get_db(arg.db)
	if !ok {
		return plugin_error("ValidationError", "invalid db handle")
	}

	stmt, prep_error := prepare_statement(db, arg.sql)
	if prep_error != nil {
		return prep_error
	}
	defer sqlite3_finalize(stmt)

	owned_texts := make([dynamic]cstring)
	defer free_owned_texts(&owned_texts)

	bind_error := bind_params(db, stmt, arg.params, &owned_texts)
	if bind_error != nil {
		return bind_error
	}

	b := strings.builder_make()
	defer strings.builder_destroy(&b)

	strings.write_string(&b, `{"rows":[`)

	first_row := true
	col_count := int(sqlite3_column_count(stmt))

	for {
		rc := sqlite3_step(stmt)

		if rc == SQLITE_DONE {
			break
		}

		if rc != SQLITE_ROW {
			return sqlite_error(db, "SQLiteStepError", "sqlite query step failed")
		}

		if !first_row {
			strings.write_byte(&b, ',')
		}

		first_row = false

		strings.write_byte(&b, '{')

		for col in 0..<col_count {
			if col > 0 {
				strings.write_byte(&b, ',')
			}

			name := cstring_to_string(sqlite3_column_name(stmt, c.int(col)))

			write_json_string(&b, name)
			strings.write_byte(&b, ':')
			write_column_value(&b, stmt, col)
		}

		strings.write_byte(&b, '}')
	}

	strings.write_string(&b, `]}`)

	return return_json(strings.to_string(b))
}

handle_busy_timeout :: proc(arg: SQLite_Arg) -> cstring {
	db, ok := get_db(arg.db)
	if !ok {
		return plugin_error("ValidationError", "invalid db handle")
	}

	if arg.ms < 0 {
		return plugin_error("ValidationError", "busy timeout cannot be negative")
	}

	rc := sqlite3_busy_timeout(db, c.int(arg.ms))
	if rc != SQLITE_OK {
		return sqlite_error(db, "SQLiteBusyTimeoutError", "failed to set busy timeout")
	}

	return success_empty()
}

handle_enable_wal :: proc(arg: SQLite_Arg) -> cstring {
	db, ok := get_db(arg.db)
	if !ok {
		return plugin_error("ValidationError", "invalid db handle")
	}

	err := exec_raw(db, "PRAGMA journal_mode = WAL")
	if err != nil {
		return err
	}

	return success_empty()
}

handle_close_all :: proc() -> cstring {
	for id, db in dbs {
		if db != nil {
			sqlite3_close(db)
		}

		delete_key(&dbs, id)
	}

	return success_empty()
}

handle_version :: proc() -> cstring {
	return return_json(`{"name":"tiny-sqlite","version":"0.2.0","preparedStatements":true}`)
}

@(export, link_name = "TinyPluginCall")
TinyPluginCall :: proc "c" (method_c: cstring, payload_c: cstring) -> cstring {
	context = runtime.default_context()

	sync.mutex_lock(&dbs_mutex)
	defer sync.mutex_unlock(&dbs_mutex)

	ensure_state()

	method := cstring_to_string(method_c)
	payload := cstring_to_string(payload_c)

	req: Plugin_Request

	err := json.unmarshal_string(payload, &req)
	if err != nil {
		return plugin_error("JsonError", "bad json payload")
	}
	defer free_request(&req)

	if req.method != "" && req.method != method {
		return plugin_error("MethodMismatch", "method parameter does not match payload method")
	}

	switch method {
	case "version":
		return handle_version()

	case "closeAll":
		return handle_close_all()
	}

	if len(req.args) < 1 {
		return plugin_error("ValidationError", "missing args[0]")
	}

	arg := req.args[0]

	switch method {
	case "open":
		return handle_open(arg)

	case "close":
		return handle_close(arg)

	case "exec":
		return handle_exec(arg)

	case "query":
		return handle_query(arg)

	case "busyTimeout":
		return handle_busy_timeout(arg)

	case "enableWal":
		return handle_enable_wal(arg)

	case:
		return plugin_error("UnknownMethod", "unknown sqlite method")
	}
}

@(export, link_name = "TinyPluginFree")
TinyPluginFree :: proc "c" (ptr: cstring) {
	context = runtime.default_context()

	if ptr != nil {
		libc.free(cast(rawptr)ptr)
	}
}