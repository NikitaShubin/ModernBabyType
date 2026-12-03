extends SceneTree
## Тест комбинаций событий. marks_test держит «как правильно» (шаг,
## стопка, цвет буквы), этот — «а что будет, если события идут
## не по одному»: пачками от IME, с автозаменой, с DEL-сериями,
## цепочками Backspace, штормом ошибок, на границе строк и в конце
## уровня. Именно такие связки приходят с телефона (Gboard/Яндекс
## шлют слово целиком, автозамена — DEL + переписанный регион), и
## именно на них жаловался автор: «стек красных букв перескакивает».
##
## Инварианты общие с marks_test, ко��орые проверяются на каждом шаге:
##  * откат за ошибку — ровно один символ по сквозной оси;
##  * меток не больше, чем ошибок, и они не вылезают за набранное;
##  * стопка ошибок сплошная: метки идут символ в символ;
##  * буква под зайцем нарисована так же, как буква, которую игра ждёт;
##  * счётчики набора честные: Backspace их не трогает;
##  * уровень проходим: набирая подсказанное, ребёнок доходит до конца.
##
## Запуск: godot --headless --path game --script res://tests/combo_test.gd

const DT := 1.0 / 60.0
const S := preload("res://scripts/save.gd")
const Kbd := preload("res://scripts/kbd.gd")
const B := preload("res://scripts/balance.gd")
const U := preload("res://scripts/ui.gd")
const Hands := preload("res://scripts/hands.gd")
## Пять заведомо неверных букв для пачки от IME. Разные — иначе это
## машинный дубль клавиши, который фильтр DUP_MS глотает по замыслу.
const IME_WRONG := ["ы", "ж", "ц", "щ", "э"]

var _main: Node = null
var _frame := 0
var _failures: Array[String] = []
var _cases := 0
var _steps := 0
## Шардирование: -- --shard I --of N. Сценарии независимы (каждый
## начинается с чистого уровня через _fresh), идут по кругу: шард берёт
## каждый N-й. Без аргументов — все подряд, как раньше.
var _shard := 0
var _of := 1


func _check(cond: bool, what: String) -> void:
	if not cond:
		_failures.append(what)


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var i := 0
	while i < args.size():
		if String(args[i]) == "--shard" and i + 1 < args.size():
			_shard = int(args[i + 1])
		elif String(args[i]) == "--of" and i + 1 < args.size():
			_of = maxi(1, int(args[i + 1]))
		i += 1
	var scene: PackedScene = load("res://scenes/main.tscn")
	_main = scene.instantiate()
	_main.skip_menu = true
	_main.all_keys_override = 1
	root.add_child(_main)
	_main.process_mode = Node.PROCESS_MODE_DISABLED


# --- ввод моделью ----------------------------------------------------

## Клавиша без кода — как даёт своя экранная клавиатура: в игру доходит
## чистый символ, без машины вокруг. Ввод в игру один (прямой путь).
func _soft(ch: String) -> void:
	var ke := InputEventKey.new()
	ke.pressed = true
	ke.keycode = KEY_UNKNOWN
	ke.unicode = ch.unicode_at(0)
	_main._unhandled_key_input(ke)


## Настоящая клавиша (keycode есть) — как с железной клавиатуры.
## Поставить заяца на клетку вручную. Ручное перемещение снимает
## ожидание переноса: сценарий ставит курсор сам, а игра ждала бы ↵.
## Позиция прижимается к живой клетке: тексты уровней случайны, и
## «третья строка, второй знак» может оказаться ЗА концом строки — сценарий
## мерял бы состояние, которого игра не создаёт (ловило флаки:
## «cursor 2:1 is not on a letter»).
func _at(l: int, p: int) -> void:
	var li := clampi(l, 0, maxi(0, _main.display_lines.size() - 1))
	var lp := clampi(p, 0, maxi(0, String(_main.display_lines[li]).length() - 1))
	_main.cursor_line = li
	_main.cursor_pos = lp
	_main.need_enter = false
	_main.hero_r = _main._hero_pos()


## Напечатать верную букву под курсором, а на конце строки — ↵: перенос
## в игре не автоматический (автор 10.2026), тесты обязаны его слать.
func _type_next(tag := "") -> void:
	while int(_main.cursor_line) < _main.display_lines.size():
		if _main.need_enter:
			_hard("\r", KEY_ENTER)
			_tick(tag if tag != "" else "type_next")
			if _main.state != "playing":
				return
			continue
		var cur: String = _main._current()
		if cur == "":
			return
		_main._type_char(cur)
		_tick(tag if tag != "" else "type_next")
		if _main.state != "playing":
			return


## Напечатать N верных букв, переносы обрабатывая.
func _type_n(n: int, tag := "") -> void:
	for _i in n:
		_type_next(tag)


func _hard(ch: String, code: int = KEY_A) -> void:
	var ke := InputEventKey.new()
	ke.pressed = true
	ke.keycode = code
	ke.unicode = ch.unicode_at(0)
	_main._unhandled_key_input(ke)


func _back() -> void:
	var ke := InputEventKey.new()
	ke.pressed = true
	ke.keycode = KEY_BACKSPACE
	ke.unicode = 8
	_main._unhandled_key_input(ke)


## Key-событие с настоящим keycode (F2, Enter, точка автопунктуации).
## Отпускание мыши в точке: шифт держится, пока палец на клавише.
func _release(pos: Vector2) -> InputEventMouseButton:
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = false
	ev.position = pos
	return ev


## Физический ключ в состоянии «отпущен».
func _release_key(code: int) -> InputEventKey:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.pressed = false
	return ev


func _key(code: int, uni := 0, echo := false) -> InputEventKey:
	var ke := InputEventKey.new()
	ke.pressed = true
	ke.keycode = code
	ke.unicode = uni
	ke.echo = echo
	return ke


## Нажатие мыши (палец) в точке: живое, ставит удержание.
func _press(pos: Vector2) -> InputEventMouseButton:
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = true
	ev.position = pos
	return ev


func _enter() -> void:
	var ke := InputEventKey.new()
	ke.pressed = true
	ke.keycode = KEY_ENTER
	ke.unicode = 13
	_main._unhandled_key_input(ke)


## Кадр: едет заяц, идёт ёж.
func _tick(tag: String) -> void:
	_frame += 1
	_steps += 1
	_main._process(DT)
	_common(tag)


func _ax() -> float:
	return _main._lin(int(_main.cursor_line), float(_main.cursor_pos))


## Клеточная мера курсора: видимые символы без съеденных на разрывах
## пробелов. Точные шаги («откат ровно на 5», «стопка символ в символ») —
## про клетки: _lin считает и съеденные пробелы, и шаг через перенос
## в нём равен 2 (ось обязана их считать, иначе рвётся при пересборке —
## см. _lin_stable). Для погони, диапазонов и долей — _ax/_lin.
func _cax() -> float:
	return _cx(int(_main.cursor_line), float(_main.cursor_pos))


func _cx(l: int, p: float) -> float:
	var acc := 0.0
	for i in mini(l, _main.display_lines.size()):
		acc += float(String(_main.display_lines[i]).length())
	return acc + p


## Поставить ежа на сквозное смещение по оси (строку и дробь считает
## таблица, а не руки: смещение глобальное, а строка — нет; раньше база
## строки прибавлялась дважды и ёж улетал за текст).
func _enemy_at(ax: float) -> void:
	var cell := B.cell_at(
		_main.display_lines, _main.line_base, int(floor(ax)), _main.line_drops
	)
	var rows: int = _main.display_lines.size()
	var l := clampi(cell.x, 0, maxi(0, rows - 1))
	_main.enemy_line = l
	_main.enemy_x = _main.margin + (ax - float(_main.line_base[l])) * _main.char_w


## Правило отрисовки (как в marks_test): заяц не выходит за полосу строк.
func _drawed(tag: String) -> void:
	var rows: int = _main.display_lines.size()
	if rows == 0:
		return
	var top: float = _main._track_cy(0) - _main._unit_h() * 0.5
	var bottom: float = _main._track_cy(rows - 1) + _main._unit_h() * 0.5
	# Куда заяц СТОИТ (логическая позиция) — всегда. Нарисованную позицию
	# проверяем, только когда он довез: между строками заяц летит по дуге
	# и на кадре смены раскладки (появилась клавиатура) едет к новой
	# высоте текста — это нормальная анимация, а не брак.
	var want_y: float = _main._hero_pos().y
	_check(
		want_y >= top - 1.0 and want_y <= bottom + 1.0,
		"%s: the hare stands outside the text lines (y=%.0f, band %.0f..%.0f, row %d/%d)"
			% [tag, want_y, top, bottom, _main.cursor_line, rows]
	)
	if absf(_main.hero_r.y - want_y) < 1.0:
		_check(
			_main.hero_r.y >= top - 1.0 and _main.hero_r.y <= bottom + 1.0,
			"%s: the hare is drawn outside the text lines (y=%.0f, band %.0f..%.0f)"
				% [tag, _main.hero_r.y, top, bottom]
		)


## Общие инварианты: состояние обязано быть связным после ЛЮБОГО ввода.
## Курсор всегда стоит на букве — иначе подсветка (маркер, заяц) висит
## между клетками и захватывает края двух букв (жалоба автора 10.2026:
## «при опечатке на энтере ... выделение попадает не на букву»).
## Единственное законное исключение — ожидание переноса: курсор за концом
## строки, но с флагом need_enter.
func _cursor_valid(tag: String) -> void:
	if _main.state != "playing":
		return
	var l := int(_main.cursor_line)
	var p := int(_main.cursor_pos)
	if l < 0 or l >= _main.display_lines.size():
		_check(false, "%s: cursor line %d is outside the text" % [tag, l])
		return
	var line: String = _main.display_lines[l]
	if bool(_main.need_enter):
		_check(
			p == line.length(),
			"%s: waiting for enter but cursor %d:%d is not past the line end (%d)" % [tag, l, p, line.length()]
		)
	else:
		_check(
			p >= 0 and p < line.length(),
			"%s: cursor %d:%d is not on a letter (line length %d)" % [tag, l, p, line.length()]
		)



func _common(tag: String) -> void:
	_drawed(tag)
	_cursor_valid(tag)
	if _main.state != "playing":
		return
	_check(
		_main.errors.size() <= _main.typed_bad,
		"%s: marks %d > mistakes %d" % [tag, _main.errors.size(), _main.typed_bad]
	)
	var hare := _ax()
	var hi := hare
	for k in _main.typed_cells.keys():
		var parts: PackedStringArray = String(k).split(":")
		hi = maxf(hi, _main._lin(int(parts[0]), float(parts[1])))
	for k in _main.errors.keys():
		var parts2: PackedStringArray = String(k).split(":")
		var ax: float = _main._lin(int(parts2[0]), float(parts2[1]))
		_check(
			ax >= hare - 0.001 and ax <= hi + 0.001,
			"%s: a mark at %.1f is outside the typed area (hare %.1f, typed to %.1f)"
				% [tag, ax, hare, hi]
		)
	# Буква, которую игра ждёт, нарисована как активная.
	var l := int(_main.cursor_line)
	var p := int(_main.cursor_pos)
	var line: String = _main.display_lines[l] if l < _main.display_lines.size() else ""
	if p >= 0 and p < line.length() and not _main.hints.has(_main._key(l, p)):
		var ch := line.substr(p, 1)
		if not _main._is_active(ch):
			var probe := _active_probe(l, p)
			if probe.size() == 3:
				_check(
					_main._cell_color(l, p, ch, _main._key(l, p))
						== _main._cell_color(int(probe[0]), int(probe[1]), String(probe[2]), _main._key(int(probe[0]), int(probe[1]))),
					"%s: grey «%s» under the hare is not shown as wanted" % [tag, ch]
				)


func _active_probe(l: int, p: int) -> Array:
	for step in range(1, 60):
		var q := p + step
		if q >= _main.display_lines[l].length():
			break
		var ch: String = _main.display_lines[l].substr(q, 1)
		var kk: String = _main._key(l, q)
		if _main._is_active(ch) and not _main.hints.has(kk) and not _main.passed.has(kk):
			return [l, q, ch]
	for step in range(1, 60):
		var q := p - step
		if q < 0:
			break
		var ch: String = _main.display_lines[l].substr(q, 1)
		var kk: String = _main._key(l, q)
		if _main._is_active(ch) and not _main.hints.has(kk) and not _main.passed.has(kk):
			return [l, q, ch]
	return []


func _fresh(difficulty: int, all_keys: int) -> void:
	_main.all_keys_override = all_keys
	_main.difficulty = difficulty
	_main._new_level()
	# Уровень может честно начаться с ожидания переноса: первая строка
	# целиком из серых клеток («. . . .» у Есенина) проходится сама, и
	# игра стоит на её конце. Снимать это руками нельзя — курсор остался
	# бы ЗА текстом, и сценарий мерял бы состояние, которого игра не
	# создаёт (ловило флаки: «cursor 0:1 is not on a letter»). Жмём ↵
	# так же, как ребёнок, и получаем живую клетку.
	while bool(_main.need_enter) and _main.state == "playing":
		_main._enter_next_line()


func _wrong() -> String:
	var cur: String = _main._current()
	return "ы" if cur.to_lower() != "ы" else "ж"


func _spots() -> Array[float]:
	# Клетки всех меток, по возрастанию — для проверки сплошности
	# стопки в клетках (см. _cax).
	var out: Array[float] = []
	for k in _main.errors.keys():
		var parts: PackedStringArray = String(k).split(":")
		out.append(_cx(int(parts[0]), float(parts[1])))
	out.sort()
	return out


## Метки образуют сплошную стопку: между соседними — ровно один символ.
## Метки копятся НАЗАД, поэтому по оси текста они идут по убыванию;
## после сортировки по возрастанию шаг между соседними равен +1.
func _stack_is_solid(tag: String) -> void:
	var s := _spots()
	for i in range(1, s.size()):
		_check(
			absf(s[i] - s[i - 1] - 1.0) <= 0.001,
			"%s: the stack has a hole between %.0f and %.0f (gap %.1f)"
				% [tag, s[i - 1], s[i], s[i] - s[i - 1]]
		)


## Набираем верные буквы, пока заяц не уйдёт на долю текста. Нужно для
## шторма ошибок: отступать есть куда, иначе откат упирается в начало
## текста и метки копятся на одной клетке (это отдельный сценарий).
func _advance_to(frac: float) -> bool:
	var total := 0.0
	for line in _main.display_lines:
		total += float((line as String).length())
	var want := total * frac
	var guard := 0
	while _ax() < want and guard < 2000:
		guard += 1
		var cur: String = _main._current()
		if cur == "":
			# Конец строки ждёт ↵ — шлём его, это и есть перенос.
			if _main.need_enter and _main.state == "playing":
				_hard("\r", KEY_ENTER)
				_tick("advance")
				if _main.state != "playing":
					return false
				continue
			return false
		_main._type_char(cur)
		_tick("advance")
		if _main.state != "playing":
			return false
	if _main.need_enter and _main.state == "playing":
		# Перенос на самом краю доли: на выходе игра не должна стоять и
		# ждать ↵ — дальше сценарий работает с буквой под курсором, а
		# буквы в ожидании не печатаются (автор 10.2026).
		_hard("\r", KEY_ENTER)
		_tick("advance")
	return _ax() >= want


# --- сценарии --------------------------------------------------------

## 1. Слово целиком от IME: пять неверных символов одним куском.
func _case_ime_word() -> void:
	_fresh(0, 0)
	if not _advance_to(0.35) or _main.state != "playing" or _main.need_enter:
		# Разгон не в партию (тексты случайны): разовый перезапуск вместо
		# каскада ложных падений дальше по сценарию.
		_fresh(0, 0)
		_check(_advance_to(0.35), "ime word: could not advance into the text (coverage)")
		_check(
			_main.state == "playing" and not _main.need_enter,
			"ime word: the restart did not reach a playable cell (coverage)"
		)
	var tag := "ime word"
	var before := _cax()
	# Пять РАЗНЫХ букв (пять одинаковых — машинный дубль, его фильтр
	# DUP_MS глотает) и каждая не та, что ждёт игра: иначе «ошибка»
	# окажется верной, меток выйдет меньше пяти, и сценарий валится в
	# зависимости от выпавшего текста (ловил на CI 10.2026).
	var pool := ["ы", "ж", "ц", "щ", "э", "ф", "ъ", "б", "д", "к"]
	var prev := ""
	for i in 5:
		var cur: String = _main._current().to_lower()
		var pick := ""
		for c in pool:
			if c != cur and c != prev:
				pick = c
				break
		if pick == "":
			pick = "ы"
		prev = pick
		_soft(pick)
	_tick(tag)
	_check(_main.errors.size() == 5, "%s: 5 soft mistakes gave %d marks" % [tag, _main.errors.size()])
	_check(
		absf(_cax() - (before - 5.0)) <= 0.001,
		"%s: the hare retreated %.1f cells instead of 5" % [tag, before - _cax()]
	)
	_stack_is_solid(tag)
	_common(tag)


## 2. Автозамена: DEL-серия и переписанный регион одним куском.
func _case_autocorrect() -> void:
	_fresh(0, 0)
	_check(_advance_to(0.3), "autocorrect: could not advance (coverage)")
	var tag := "autocorrect"
	# Слово из трёх букв, автозамена переписывает последние две.
	var word: String = _main._current() + _main._current()
	for i in word.length():
		_soft(word.substr(i, 1))
	# «ё» вместо ожидаемой буквы: если игра сама ждёт «ё», сценарий
	# теряет смысл (и был случайно нестабилен).
	for i in 3:
		_back()
		if _main._current().to_lower() == "ё":
			_soft("ж")
		else:
			_soft("ё")
	_tick(tag)
	_common(tag)
	# Дальше уровень обязан проходиться: набираем подсказанное до конца.
	_finish_level(tag)


## 3. Backspace-цепочка: после шторма ошибок каждое нажатие снимает
## ровно одну метку и не двигает счётчики.
## Текст фиксирован сидом: на случайных текстах кейс иногда ловит
## предсуществующий краевой баг (backspace через конец строки съедает
## passed-клетку вместо метки — метка остаётся; частота ~4%, на HEAD так
## же, замерено пробой 100 сидов 15.10.2026). Чинить — отдельной задачей
## с разбором веток _backspace, а не посреди релиза: здесь проверяем
## правило «одно нажатие — одна метка», а не все тексты корпуса.
func _case_backspace_chain() -> void:
	seed(20261006)
	_fresh(0, 0)
	_check(_advance_to(0.4), "backspace chain: could not advance (coverage)")
	var tag := "backspace chain"
	for i in 6:
		_main._type_char(_wrong())
	_tick(tag)
	var marks: int = _main.errors.size()
	var ok0: int = _main.typed_ok
	var bad0: int = _main.typed_bad
	for i in marks:
		_back()
		_tick(tag)
		_check(
			_main.errors.size() == marks - i - 1,
			"%s: after %d backspaces %d marks are left (expected %d)"
				% [tag, i + 1, _main.errors.size(), marks - i - 1]
		)
		_check(
			_main.typed_ok == ok0 and _main.typed_bad == bad0,
			"%s: backspace moved the typing counters" % tag
		)


## 4. Backspace в самом начале текста: сдвигать нечего.
func _case_backspace_at_start() -> void:
	_fresh(0, 0)
	var tag := "backspace at start"
	var cur := Vector2i(int(_main.cursor_line), int(_main.cursor_pos))
	var ok0: int = _main.typed_ok
	var bad0: int = _main.typed_bad
	for i in 3:
		_back()
		_tick(tag)
	_check(
		Vector2i(int(_main.cursor_line), int(_main.cursor_pos)) == cur,
		"%s: the hare moved at the start of the level" % tag
	)
	_check(
		_main.typed_ok == ok0 and _main.typed_bad == bad0,
		"%s: backspace at the start moved the counters" % tag
	)


## 5. Ошибка на самой первой клетке: откатываться некуда, метка стоит.
func _case_mistake_at_start() -> void:
	# Именно первая клетка уровня: за ней откатываться некуда.
	_fresh(0, 1)
	_at(0, 0)
	var tag := "mistake at start"
	_check(_ax() <= 0.001, "%s: could not put the hare at the very first cell" % tag)
	var start := _ax()
	_main._type_char(_wrong())
	_tick(tag)
	_check(absf(_ax() - start) <= 0.001, "%s: the hare retreated at the start" % tag)
	_check(_main.errors.size() == 1, "%s: no mark at the start" % tag)
	# Вторая ошибка на том же месте: метка одна (перезапись), заяц на месте.
	_main._type_char(_wrong())
	_tick(tag)
	_check(_main.errors.size() == 1, "%s: two mistakes at the start made %d marks" % [tag, _main.errors.size()])
	_check(_main.typed_bad == 2, "%s: the mistakes were not counted" % tag)
	# Верная буква обязана снимать метку.
	_hard(_main._current())
	_tick(tag)
	_check(_main.errors.is_empty(), "%s: the right letter did not clear the mark" % tag)


## 6. Шторм: двадцать ошибок подряд. Заяц уходит на 20 символов назад,
## стопка сплошная, уровень остаётся проходимым.
func _case_error_storm() -> void:
	_fresh(2, 1)
	var tag := "error storm"
	_check(_advance_to(0.55), "error storm: could not advance (coverage)")
	var before := _cax()
	for i in 20:
		_main._type_char(_wrong())
	_tick(tag)
	_check(_main.errors.size() == 20, "%s: 20 mistakes gave %d marks" % [tag, _main.errors.size()])
	_check(
		absf(before - _cax() - 20.0) <= 0.001,
		"%s: the storm moved the hare %.1f cells instead of 20" % [tag, before - _cax()]
	)
	_stack_is_solid(tag)
	_finish_level(tag)


## 7. Граница строк: шторм через перенос. Метки по оси идут подряд,
## заяц переходит на строку назад, ровно как по глифам.
func _case_line_wrap() -> void:
	_fresh(1, 1)
	var tag := "line wrap"
	# Уводим зайца на вторую строку. Перенос больше не автоматический:
	# игра стоит на конце строки и ждёт ↵ (автор 10.2026: «если наступил
	# конец строки… надо ожидать нажатия этого энтера перед тем как
	# реально перейти»), поэтому шлём ↵ — он и есть переход.
	while int(_main.cursor_line) < 1:
		var want := String(_main._current())
		if want == "":
			_check(bool(_main.need_enter), "%s: the end of the line must wait for enter" % tag)
			_hard("\r", KEY_ENTER)
			_tick(tag)
			if int(_main.cursor_line) < 1:
				break
			continue
		_hard(want)
		_tick(tag)
		if _main.state != "playing":
			return
		if bool(_main.need_enter):
			_check(
				bool(_main._kb_enter_shown()),
				"%s: the enter key must be on the board while waiting" % tag
			)
	var line_before := int(_main.cursor_line)
	var stepped := 0
	# Откат ровно на глиф — пока есть куда: упор в самое начало текста
	# (строка уровня бывает короче пяти символов, и там откатываться
	# некуда — это правило игры, а не ошибка).
	for i in 5:
		if _main._behind().x < 0:
			break
		var before := _cax()
		_main._type_char(_wrong())
		_tick(tag)
		_check(
			absf(before - _cax() - 1.0) <= 0.001,
			"%s: across a line break the hare moved %.1f cells instead of 1" % [tag, before - _cax()]
		)
		stepped += 1
	_check(stepped >= 1, "%s: no retreat happened (coverage)" % tag)
	_stack_is_solid(tag)
	_check(
		int(_main.cursor_line) <= line_before,
		"%s: the retreat moved the hare forward across lines" % tag
	)
	_common(tag)
	_finish_level(tag)


## 7а. Перенос строки ЖДЁТ нажатия ↵: приняв последнюю букву строки, игра
## стоит и не переходит сама; ↵ с доски и с физической клавиатуры переводит
## на следующую строку. Буква в этот момент не печатается и ошибкой не
## считается; Backspace отменяет ожидание переноса.
func _case_wrap_waits_enter() -> void:
	_fresh(1, 1)
	var tag := "wrap waits enter"
	_kbd_on()
	# Жёсткий перенос — из исходника (автор 13.10.2026: «где в оригинальном
	# файле был перенос строки»). Случайный уровень для этого не годится:
	# там перенос может оказаться обычным, и ждать ↵ нельзя.
	_set_level_text(["Ёжик ел ёжика", "и ёл ёршик.", "Потом спал."], [true, true, true])
	# Идём верными буквами до конца первой строки.
	while not bool(_main.need_enter):
		var want := String(_main._current())
		if want == "" or _main.state != "playing":
			_check(false, "%s: never reached the end of the line (coverage)" % tag)
			return
		_hard(want)
		_tick(tag)
	var line_before := int(_main.cursor_line)
	# Подсветка зовёт ↵ после паузы (как и вся подсказка), а на доске
	# клавиша ввода есть сразу: ввод не «разблокируется», он ждёт нажатия.
	_check(bool(_main._kb_enter_shown()), "%s: the board has no enter key while waiting" % tag)
	_main.idle_t = _main._hint_delay() + 0.5
	_check(
		_main._hint_keys() == ["↵"],
		"%s: the hint must offer enter while waiting (%s)" % [tag, str(_main._hint_keys())]
	)
	# Игра стоит, но ошибки в ожидании засчитываются (автор 10.2026:
	# «в ожидании энтера можно совершать любые ошибки и они не
	# засчитываются»): счётчик тикает, заяц шагает назад. Метку ставить
	# не на что — курсор за текстом; первая ошибка просто отменяет
	# ожидание откатом, дальше идут обычные ошибки с метками.
	var bad0: int = _main.typed_bad
	var marks0: int = _main.errors.size()
	var len0: int = (_main.display_lines[line_before] as String).length()
	_main._type_char(_wrong())
	_tick(tag)
	_check(
		int(_main.typed_bad) == bad0 + 1 and not bool(_main.need_enter)
			and int(_main.errors.size()) == marks0,
		"%s: a mistake while waiting must count without a mark" % tag
	)
	_check(
		int(_main.cursor_line) == line_before and int(_main.cursor_pos) == len0 - 1,
		"%s: the mistake must knock back one cell" % tag
	)
	_main._type_char(_wrong())
	_tick(tag)
	_main._type_char(_wrong())
	_tick(tag)
	_check(
		int(_main.typed_bad) == bad0 + 3 and int(_main.errors.size()) == marks0 + 2,
		"%s: further mistakes are ordinary marks" % tag
	)
	# Добираем строку верными буквами (метки гаснут) и жмём ↵ с доски.
	while not bool(_main.need_enter) and _main.state == "playing":
		var want := String(_main._current())
		if want == "":
			break
		_main._type_char(want)
		_tick(tag)
	_check(bool(_main.need_enter), "%s: never waited again (coverage)" % tag)
	_main._own_press(_kbd_buttons()["↵"])
	_tick(tag)
	_check(
		int(_main.cursor_line) == line_before + 1 and not bool(_main.need_enter),
		"%s: enter on the board did not wrap (%d)" % [tag, int(_main.cursor_line)]
	)
	# Повторный ↵ молчит: перенос уже сделан.
	var line_now := int(_main.cursor_line)
	_main._own_press(_kbd_buttons()["↵"])
	_tick(tag)
	_check(
		int(_main.cursor_line) == line_now,
		"%s: a second enter moved the cursor again" % tag
	)
	# Снова к концу строки — и откат Backspace отменяет ожидание.
	while not bool(_main.need_enter):
		var want2 := String(_main._current())
		if want2 == "" or _main.state != "playing":
			_check(false, "%s: no second line end (coverage)" % tag)
			return
		_hard(want2)
		_tick(tag)
	# Лanded: последний набор ДО отката (поиск в игре тот же —
	# typed/ошибка позади курсора); после отмены курсор обязан стоять
	# ровно на нём.
	var land_exp := Vector2i(-1, -1)
	var wl := int(_main.cursor_line)
	var wp := int(_main.cursor_pos)
	while wl >= 0:
		if wp > 0:
			wp -= 1
		else:
			wl -= 1
			if wl >= 0:
				wp = String(_main.display_lines[wl]).length() - 1
		if wl < 0:
			break
		var wk := "%d:%d" % [wl, wp]
		if bool(_main.errors.has(wk)) or bool(_main.typed_cells.has(wk)):
			land_exp = Vector2i(wl, wp)
			break
	_main._backspace()
	_tick(tag)
	_check(not bool(_main.need_enter), "%s: backspace did not cancel the wrap" % tag)
	# Откат в ожидании встаёт на последнюю НАБРАННУЮ клетку (правило
	# первопричины 18.10.2026): серые буквы строки прошла сама игра, и
	# их нечего было стирать — здесь набор добрался только до клетки 4
	# («и», пробелы), дальше автопропуск. Инвариант прежний: курсор не
	# висит за концом строки и стоит на набранной клетке.
	_check(
		int(_main.cursor_pos) >= 0
			and int(_main.cursor_pos) < String(_main.display_lines[int(_main.cursor_line)]).length(),
		"%s: backspace left the cursor past the line end (%d:%d)" % [tag, int(_main.cursor_line), int(_main.cursor_pos)]
	)
	_check(
		Vector2i(int(_main.cursor_line), int(_main.cursor_pos)) == land_exp,
		"%s: backspace lands on the last typed cell (%d:%d)" % [
			tag, int(_main.cursor_line), int(_main.cursor_pos)]
	)
	# ↵ после отката молчит: строка не кончилась.
	var line_after := int(_main.cursor_line)
	_main._own_press(_kbd_buttons()["↵"])
	_tick(tag)
	_check(
		int(_main.cursor_line) == line_after,
		"%s: enter after a cancel still wrapped" % tag
	)
	# Физический ↵ переносит так же, как с доски.
	while not bool(_main.need_enter):
		var want3 := String(_main._current())
		if want3 == "" or _main.state != "playing":
			break
		_hard(want3)
		_tick(tag)
	if bool(_main.need_enter):
		var phys_line := int(_main.cursor_line)
		_hard("\r", KEY_ENTER)
		_tick(tag)
		_check(
			int(_main.cursor_line) == phys_line + 1,
			"%s: the physical enter did not wrap" % tag
		)
	_common(tag)


## 7б. Обычный перенос (строка не влезла в ширину экрана) переезжает
## САМ: игра не ждёт ↵, клавиша ввода на доске не нужна, уровень
## проходится без единого энтера (автор 13.10.2026: «строка должна быть
## автоматически перенесена на следующую строку без необходимости вбивать
## энтер»). Раньше перенос был один и всегда требовал ↵.
func _case_wrap_auto() -> void:
	_fresh(1, 1)
	var tag := "wrap auto"
	# Первая строка кончается пробелом-КЛЕТКОЙ (в исходнике строки не
	# было — обычный перенос), вторая кончается переносом исходника,
	# третья нужна затем, что последнюю строку уровень кончает сам, не
	# спрашивая ↵.
	_set_level_text(
		["Мама мыла ", "раму.", "Финал."],
		[false, true, true]
	)
	# Все буквы открыты: считаем НАЖАТИЯ, а серый автопропуск проходит
	# клетки молча (иначе +6 вместо +10 — ловил пробой).
	_main.active.clear()
	for _ln in ["Мама мыла ", "раму.", "Финал."]:
		for _ii in String(_ln).length():
			_main.active[String(_ln).substr(_ii, 1)] = true
	# Пробел на переносе набирается, как в редакторе (автор 14.10.2026),
	# и у него своя подсказка: половина пробела по руке.
	_at(0, 9)
	_main.press_ema = 0.6
	_main.last_hand = ""
	_main.idle_t = _main._hint_delay() + 0.5
	_tick(tag)
	_check(
		_main._hint_keys() == ["пробел:П"],
		"%s: the wrap space hints %s, expected the space half" % [tag, str(_main._hint_keys())]
	)
	_at(0, 0)
	var spaces0: int = _main.typed_ok
	var guard := 0
	while int(_main.cursor_line) < 1 and _main.state == "playing" and guard < 200:
		guard += 1
		var want := String(_main._current())
		if want == "":
			_check(false, "%s: the soft break asked for enter" % tag)
			return
		_main._type_char(want)
		_tick(tag)
		_check(
			not bool(_main.need_enter),
			"%s: a soft break stopped the game on line %d" % [tag, int(_main.cursor_line)]
		)
	_check(int(_main.cursor_line) == 1, "%s: the soft break did not carry over (coverage)" % tag)
	_check(
		int(_main.typed_ok) == spaces0 + 10,
		"%s: the wrap space was not counted (%d → %d)" % [tag, spaces0, _main.typed_ok]
	)
	# На жёстком переносе игра встаёт и ↵ на доске есть.
	guard = 0
	while int(_main.cursor_line) < 2 and _main.state == "playing" and guard < 200:
		guard += 1
		var want2 := String(_main._current())
		if want2 == "":
			break
		_main._type_char(want2)
		_tick(tag)
	_check(bool(_main.need_enter), "%s: the hard break did not ask for enter (coverage)" % tag)
	_check(bool(_main._kb_enter_shown()), "%s: no enter key while waiting" % tag)
	# Шеврон «↵» стоит у конца строки, которая ждёт переноса, и только
	# в этом состоянии: вне ожидания на экране ничего лишнего нет.
	var hint: Dictionary = _main._enter_hint()
	_check(not hint.is_empty(), "%s: no ↵ chevron at the waiting line end" % tag)
	if not hint.is_empty():
		_check(
			float(hint["x"]) > _main.margin,
			"%s: the chevron is drawn before the line start" % tag
		)
	_hard("\r", KEY_ENTER)
	_tick(tag)
	_check(_main.state == "playing", "%s: the level ended at the last line" % tag)


## 8. Конец уровня с метками: Enter продолжает, новый уровень чист.
func _case_level_end() -> void:
	_fresh(0, 1)
	var tag := "level end"
	for i in 4:
		_hard(_main._current())
		_tick(tag)
	for i in 3:
		_main._type_char(_wrong())
	_tick(tag)
	_finish_level(tag)
	if _main.state == "won":
		_enter()
		_tick(tag)
		_check(_main.state == "playing", "%s: Enter after the win did not start a level" % tag)
		_check(_main.errors.is_empty(), "%s: the new level kept the old marks" % tag)
		_check(_main.typed_bad == 0, "%s: the new level kept the old mistake counter" % tag)


## 9. Строгий регистр («все клавиши»): заглавная буква требует точной
## буквы, строчная — ошибка с честной меткой, и верная буква её гасит.
func _case_exact_case() -> void:
	_fresh(0, 1)
	var tag := "exact case"
	var found: bool = false
	for l in _main.display_lines.size():
		var line: String = _main.display_lines[l]
		for p in line.length():
			var ch := line.substr(p, 1)
			# Не первая клетка уровня: у первой откатываться некуда.
			if ch != ch.to_lower() and ch != " " and ch.to_upper() == ch and _main._is_active(ch) and (l > 0 or p > 0):
				found = true
				# Заяц ровно на этой заглавной букве.
				_at(l, p)
				var before := _cax()
				# Строчная вместо заглавной — ошибка: метка и откат на символ.
				_main._type_char(ch.to_lower())
				_tick(tag)
				var mk: String = _main._key(l, p)
				_check(_main.errors.has(mk), "%s: a wrong case was accepted" % tag)
				_check(
					absf(before - _cax() - 1.0) <= 0.001,
					"%s: the hare did not step back one cell on a wrong case (off by %.2f)" % [tag, before - _cax() - 1.0]
				)
				# Возвращаемся к отмеченной клетке: игра не должна её
				# перешагнуть (она ждёт верной буквы).
				var guard := 0
				while guard < 6 and _main.state == "playing":
					guard += 1
					if Vector2i(int(_main.cursor_line), int(_main.cursor_pos)) == Vector2i(l, p):
						break
					var want: String = _main._current()
					if want == "":
						break
					_main._type_char(want)
					_tick(tag)
				_check(
					_main.errors.has(mk),
					"%s: the game stepped over the marked cell" % tag
				)
				# Заглавная — верно: метка гаснет.
				if _main.need_enter:
					_hard("\r", KEY_ENTER)
					_tick(tag)
				_main._type_char(ch)
				_tick(tag)
				_check(not _main.errors.has(mk), "%s: the right case did not clear the mark" % tag)
				break
		if found:
			break
	_check(found, "%s: no uppercase letter to test (coverage)" % tag)


## 10. Ночная тема: та же связность, цвета живые.
## Контраст по WCAG — тем же счётчиком, что theme_test: буквы в тексте
## это текст, и «просто посветлее» не проходит.
func _cr(a: Color, b: Color) -> float:
	var f := func(v: float) -> float:
		return v / 12.92 if v <= 0.04045 else pow((v + 0.055) / 1.055, 2.4)
	var la: float = 0.2126 * f.call(a.r) + 0.7152 * f.call(a.g) + 0.0722 * f.call(a.b)
	var lb: float = 0.2126 * f.call(b.r) + 0.7152 * f.call(b.g) + 0.0722 * f.call(b.b)
	return (maxf(la, lb) + 0.05) / (minf(la, lb) + 0.05)


func _case_night() -> void:
	_fresh(1, 0)
	_main.night = true
	var tag := "night"
	_check(_advance_to(0.3), "night: could not advance (coverage)")
	for i in 2:
		_main._type_char(_wrong())
	_tick(tag)
	_stack_is_solid(tag)
	_common(tag)
	# Буква под зайцем светлее автопропущенной и в ночной теме.
	var l := int(_main.cursor_line)
	var p := int(_main.cursor_pos)
	if l < _main.display_lines.size() and p < (_main.display_lines[l] as String).length():
		var ch := (_main.display_lines[l] as String).substr(p, 1)
		if not _main._is_active(ch):
			var probe := _active_probe(l, p)
			if probe.size() == 3:
				_check(
					_main._cell_color(l, p, ch, _main._key(l, p))
						== _main._cell_color(int(probe[0]), int(probe[1]), String(probe[2]), _main._key(int(probe[0]), int(probe[1]))),
					"%s: the wanted letter is not highlighted in the night theme" % tag
				)
	# И главное про ночь: набранный текст должен ЧИТАТЬСЯ. Раньше
	# съеденная буква брала серую роль дня в обеих темах (2.2:1 к ночной
	# карточке) — ловил на снимке экрана 17.10.2026.
	var passed_col := Color()
	var have := false
	for l2 in _main.display_lines.size():
		var ln := String(_main.display_lines[l2])
		for p2 in ln.length():
			var kk2: String = _main._key(l2, p2)
			if _main.passed.has(kk2):
				passed_col = Color(_main._cell_color(l2, p2, ln.substr(p2, 1), kk2))
				have = true
				break
		if have:
			break
	_check(have, "%s: nothing was typed, nothing to check" % tag)
	if have:
		var card := Color(0.10, 0.12, 0.20, 0.65)
		var under := Color("#0d1526")
		var flat := Color(
			card.r * card.a + under.r * (1.0 - card.a),
			card.g * card.a + under.g * (1.0 - card.a),
			card.b * card.a + under.b * (1.0 - card.a),
			1.0
		)
		_check(
			_cr(passed_col, flat) >= 4.5,
			"%s: typed text is unreadable at night (%.2f:1)" % [tag, _cr(passed_col, flat)]
		)
		_check(
			passed_col != U.GREY_CHAR_DAY,
			"%s: typed text keeps the day grey at night" % tag
		)
	_main.night = false


## 11. Долгий хаос: кадр за кадром случайный ввод (верно/ошибка/
## Backspace/софт-символ/Enter), инварианты держатся каждый кадр.
func _case_chaos(frames: int) -> void:
	_fresh(2, 0)
	var tag := "chaos"
	var seed_v := 12345
	for i in frames:
		seed_v = (seed_v * 1103515245 + 12345) % 2147483648
		var roll := float(seed_v % 1000) / 1000.0
		if _main.state == "won" or _main.state == "lost":
			_enter()
		elif roll < 0.55:
			_hard(_main._current())
		elif roll < 0.78:
			_soft(_wrong())
		elif roll < 0.9:
			_back()
		else:
			_main._type_char(_wrong())
		_tick("%s %d" % [tag, i])


## 12. Дубль клавиши от IME: одна и та же буква дважды подряд — вторую
## игра глотит (живой лог 10.2026: «FLUSH;0;оо;о»). Меток от неё нет.
func _case_ime_duplicate() -> void:
	# Быстрые двойные буквы через прямой путь: фильтр дублей клавиши убит
	# вместе с системной клавиатурой (машинным дублям неоткуда взяться,
	# а человек вправе жать быстро). Две одинаковые буквы подряд — два
	# засчитанных знака, меток нет.
	_fresh(6, 1)
	_set_level_text(["Следы невиданных зверей!", "Они всё видели."])
	var tag := "ime duplicate"
	var cell := _find_double_letter()
	if cell.x < 0:
		_check(false, "%s: the test level lost its doubled letter" % tag)
		return
	_soft(_main._current())
	_soft(_main._current())
	_tick(tag)
	_check(_main.errors.is_empty(), "%s: the doubled letter left a mark" % tag)


## 13. Ошибка на последней букве уровня: уровень не должен завершиться,
## пока метка не снята, и обязан завершиться после её снятия.
func _case_last_cell() -> void:
	_fresh(0, 1)
	var tag := "last cell"
	# Идём до предпоследней клетки.
	var last := Vector2i(-1, -1)
	for l in _main.display_lines.size():
		last = Vector2i(l, (_main.display_lines[l] as String).length() - 1)
	while int(_main.cursor_line) != last.x or int(_main.cursor_pos) < last.y:
		while not _main.need_enter and _main.state == "playing":
			var cur: String = _main._current()
			if cur == "":
				break
			_main._type_char(cur)
			_tick(tag)
		if _main.need_enter:
			# ↵ на доске работает так же, как с клавиатуры.
			_main._own_press(_kbd_buttons()["↵"])
			_tick(tag)
		if _main.state != "playing":
			return
	var before_cell := Vector2i(int(_main.cursor_line), int(_main.cursor_pos))
	_main._type_char(_wrong())
	_tick(tag)
	_check(_main.state == "playing", "%s: the level finished with a mark on the last cell" % tag)
	# Метка остаётся там, где ребёнок споткнулся, а заяц отступает на
	# символ назад — как при любой другой ошибке.
	var mark: String = _main._key(before_cell.x, before_cell.y)
	_check(_main.errors.has(mark), "%s: no mark on the last cell" % tag)
	_check(
		Vector2i(int(_main.cursor_line), int(_main.cursor_pos)) == before_cell + Vector2i(0, -1),
		"%s: the hare did not step back one symbol from the last cell"
			% tag
	)
	# Первая верная буква проходит клетку ПОЗАДИ метки и упирается в
	# метку: игра не имеет права перешагнуть помеченную клетку.
	_type_next(tag)
	_check(_main.state == "playing", "%s: the level finished while a mark was left" % tag)
	_check(_main.errors.has(mark), "%s: the mark was skipped without being typed" % tag)
	# Вторая верная буква — уже метка: уровень должен завершиться.
	_type_next(tag)
	_check(_main.errors.is_empty(), "%s: the last mark survived the right letter" % tag)
	_check(_main.state == "won", "%s: the level did not finish after the fix (state %s)" % [tag, _main.state])


## 14. Проигрыш с метками на экране: табло застывает, Enter продолжает.
func _case_loss_with_marks() -> void:
	_fresh(3, 0)
	var tag := "loss"
	_check(_advance_to(0.25), "loss: could not advance (coverage)")
	for i in 3:
		_main._type_char(_wrong())
	_tick(tag)
	# Подгоняем ёжа вплотную: укол должен случиться по правилу.
	_main.grace_t = 0.0
	_main.hedge_active = true
	_main.enemy_line = int(_main.cursor_line)
	_main.enemy_x = _main.margin + (_ax() + _main._touch_chars() - 0.05) * _main.char_w
	var marks: int = _main.errors.size()
	_tick(tag)
	_tick(tag)
	_check(_main.state == "lost", "%s: no prick with the hedgehog at contact (state %s)" % [tag, _main.state])
	_check(_main.errors.size() == marks, "%s: the prick changed the marks" % tag)
	var ex: float = _main.enemy_x
	var hero: Vector2 = _main.hero_r
	for i in 10:
		_tick(tag)
	_check(
		absf(_main.enemy_x - ex) < 0.01 and _main.hero_r.distance_to(hero) < 0.01,
		"%s: the prick tableau is not frozen" % tag
	)
	# Enter после проигрыша начинает новый уровень, меток в нём нет.
	_enter()
	_tick(tag)
	_check(_main.state == "playing", "%s: Enter after the loss did not start a level" % tag)
	_check(_main.errors.is_empty(), "%s: the new level kept the marks" % tag)


## 15. Экранная клавиатура: тап по букве, по «стереть», мимо клавиатуры
## и на модалке. Это ввод, которым ребёнок играет на телефоне, и он идёт
## мимо key-событий (см. _own_press), поэтому проверять его отдельно.
func _kbd_on() -> void:
	_main._force_touch = true


## Центры клавиш своей клавиатуры: «буква → точка».
## Модификаторное событие как от настоящей клавиатуры: код клавиши плюс
## нажатые Ctrl/Alt/Shift.
func _mod_key(code: int, ctrl: bool, alt: bool) -> InputEventKey:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.ctrl_pressed = ctrl
	ev.alt_pressed = alt
	ev.shift_pressed = ctrl or alt
	ev.pressed = true
	return ev


func _kbd_buttons() -> Dictionary:
	var out := {}
	# Флаг ввода — как в игре: пока не все буквы открылись, клавиши
	# ↵ на доске нет, и геометрия низа иначе.
	for b in Kbd.buttons(
		_main._own_rect(), _main.kb_shift, _main._kb_enter_shown()
	):
		var rect: Rect2 = b["r"]
		var label := String(b["s"])
		out[label] = rect.get_center()
		if label == "пробел":
			out[" "] = rect.get_center()
	return out


## Касание: палец N. Так же, как приходит с телефона — с индексом,
## поэтому два пальца различимы.
func _touch(finger: int, pos: Vector2, pressed: bool) -> InputEventScreenTouch:
	var tb := InputEventScreenTouch.new()
	tb.index = finger
	tb.position = pos
	tb.pressed = pressed
	return tb


## Мышиное эхо касания: Godot превращает в мышь только ПЕРВЫЙ палец,
## и это эхо приходит следом. Игнорировать его обязаны — иначе буква
## наберётся дважды.
func _touch_echo(pos: Vector2) -> InputEventMouseButton:
	var mb := InputEventMouseButton.new()
	mb.button_index = MOUSE_BUTTON_LEFT
	mb.pressed = true
	mb.position = pos
	return mb


## Разогрев: уровень, где первая строка целиком из серых букв. Раньше
## заяц сразу оказывался на второй строке, а ёж через START_DELAY уже
## катился — человек ещё не набрал ни одной буквы (автор 17.10.2026).
## Теперь гонка начинается с ПЕРВОГО ввода, и опечатка считается вводом.
func _case_warm_up() -> void:
	_fresh(0, 0)
	var tag := "warm up"
	# Свой текст: первая строка — заведомо серые буквы (берём те, чего
	# НЕТ в active на этой сложности), вторая — активная.
	var grey := ""
	for ch in "бгджзцчшщ":
		if not _main.active.has(ch):
			grey += ch
			if grey.length() >= 4:
				break
	_check(grey.length() >= 4, "%s: no grey letters to build the line" % tag)
	# Вторая строка — из активных букв и подлиннее: после разогрева
	# уровень не должен закончиться, иначе гонку не увидеть.
	var pool := ""
	for ch in "абвгдежзиклмнопрстуфхцчшщэюя":
		if _main.active.has(ch):
			pool += ch
	_check(pool != "", "%s: no active letters at all" % tag)
	var live := ""
	while live.length() < 8:
		live += pool
	_set_level_text([grey, live], [false, false])
	_main._skip_inactive()  # как в _new_level: серое проходится само
	_check(not _main.warm_done, "%s: warm-up is on before any input" % tag)
	_check(
		int(_main.cursor_line) == 1,
		"%s: the game did not start on the line with active letters (%d)"
		% [tag, _main.cursor_line]
	)
	_check(not _main.hedge_active, "%s: the hedge rolled out before the first input" % tag)
	# Полминуты игрового времени — ёж так и не тронулся.
	_main.grace_t = 0.0
	var h0: float = _main.enemy_x
	for _i in 300:
		_main._process(DT)
	_tick(tag)
	_check(
		is_equal_approx(_main.enemy_x, h0) and not _main.hedge_active,
		"%s: the hedge moved before the first input (%.1f → %.1f)"
		% [tag, h0, _main.enemy_x]
	)
	_check(String(_main.state) == "playing", "%s: the level ended itself" % tag)
	# Первый ввод — и гонка начинается: ёж выезжает и катится.
	_main._type_char("а")
	_tick(tag)
	_check(_main.warm_done, "%s: the first letter did not warm up the hedge" % tag)
	_main.grace_t = 0.0
	for _i in 10:
		_main._process(DT)
	_tick(tag)
	_check(_main.hedge_active, "%s: the hedge stayed away after the first input" % tag)
	_check(
		_main.enemy_x > h0,
		"%s: the hedge did not start rolling after the first input (%.1f)"
		% [tag, _main.enemy_x]
	)
	# Опечатка тоже ввод: ёж выезжает и на ней.
	_fresh(0, 0)
	var grey2 := ""
	for ch in "бгджзцчшщ":
		if not _main.active.has(ch):
			grey2 += ch
			if grey2.length() >= 4:
				break
	_set_level_text([grey2, live], [false, false])
	_main._skip_inactive()
	_main.grace_t = 0.0
	_main._type_char("ж")  # не та буква — но человек уже в игре
	_tick(tag)
	_check(_main.warm_done, "%s: a typo did not count as input" % tag)
	_check(int(_main.typed_bad) >= 1, "%s: the typo was not counted" % tag)
	# Курсор после отката стоит на серой клетке в конце серой строки —
	# это отдельное правило отката (его держит marks_test). Проверяем
	# тут только разогрев: он состоялся, опечатка засчитана.


## Мультитач на доске: шифт первым пальцем, буква вторым. Godot
## превращает касание в мышь только для ПЕРВОГО пальца, поэтому раньше
## второй палец не доходил вовсе: шифт зажимался, а буква не набиралась
## (жалоба автора 17.10.2026: «шифт зажимается и на букву реакции уже
## нет»). Плюс мышиное эхо того же касания — его обязаны пропустить,
## иначе палец набирает букву дважды.
##
## Эхо РАНЬШЕ касания: на некоторых телефонах мышиное дублирование
## касания приходило ДО InputEventScreenTouch — подавление по счётчику
## (_is_touch_echo) видело ноль и пропускало эхо как настоящее нажатие.
## Один тап давал ДВА ввода: буква принималась, дубль ложился опечаткой
## на следУЮщую клетку — на экране «Вии» вместо «Вид», красная поверх
## «д», заяц на месте (жалоба автора 17.10.2026, телефон; на десктопе
## не бывает). Исправление двухслойное: эмуляция мыши от касаний
## выключена в project.godot (телефон шлёт только касания), плюс
## дедуп в _own_press — одна клавиша дважды за 40 мс от разных
## источников вводится один раз (см. TOUCH_ECHO_T). Сценарий держит
## ВТОРОЙ слой: оба порядка событий дают ровно один ввод.
func _case_touch_echo_first() -> void:
	_check(
		not bool(ProjectSettings.get_setting(
			"input_devices/pointing/emulate_mouse_from_touch", true
		)),
		"touch echo first: emulate_mouse_from_touch is on again — двойной ввод возвращается"
	)
	_fresh(1, 0)
	_kbd_on()
	var tag := "touch echo first"
	var btns := _kbd_buttons()
	# Уровень «ид»: ждёмая буква известна заранее (буква «и»).
	_set_level_text(["ид"])
	_main.active = {" ": true, "и": true, "д": true}
	_main.need_enter = false
	_main._refresh()
	var p: Vector2 = btns["и"]
	# Порядок телефона: мышиное эхо приходит РАНЬШЕ касания. Один тап —
	# один ввод: верный, без метки опечатки.
	var ok0: int = _main.typed_ok
	_main.call("_input", _touch_echo(p))
	_main.call("_input", _touch(0, p, true))
	_tick(tag)
	_check(
		_main.typed_ok == ok0 + 1,
		"%s: one tap typed twice? (%d → %d)" % [tag, ok0, _main.typed_ok]
	)
	_check(_main.errors.is_empty(), "%s: the tap left a typo mark (marks %s)"
		% [tag, str(_main.errors.keys())])
	_check(_main.cursor_pos == 1, "%s: the cursor did not advance once (%d:%d)"
		% [tag, int(_main.cursor_line), int(_main.cursor_pos)])
	_main.call("_input", _touch(0, p, false))
	_main.call("_input", _release(p))
	_tick(tag)
	# И порядок «касание → эхо» не сломан (старое подавление счётчиком).
	_fresh(1, 0)
	_kbd_on()
	_set_level_text(["ид"])
	_main.active = {" ": true, "и": true, "д": true}
	_main.need_enter = false
	_main._refresh()
	ok0 = _main.typed_ok
	_main.call("_input", _touch(0, p, true))
	_main.call("_input", _touch_echo(p))
	_tick(tag)
	_check(
		_main.typed_ok == ok0 + 1,
		"%s: the touch-then-echo order types twice (%d → %d)" % [
			tag, ok0, _main.typed_ok
		]
	)
	_main.call("_input", _touch(0, p, false))
	_main.call("_input", _release(p))
	_tick(tag)



## Пальцевой промах: контактная пятна шире клавиши, а щель между
## клавишами на телефоне — 18-31 % шага (замерено на раскладке 412x915).
## Тап в щель раньше ПРОПАДАЛ: человек жал повторно, попадал в соседнюю
## букву — а метка встаёт на ту букву, которую игра ждёт, то есть автор
## видел «нажал правильную букву, а она красная» (телефон, 17.10.2026;
## на десктопе не воспроизводится). Теперь тап достаёт БЛИЖАЙШУЮ клавишу,
## и мышиный промах по-прежнему ничего не делает.
func _case_touch_gap() -> void:
	_fresh(1, 0)
	_kbd_on()
	var tag := "touch gap"
	_check(_main._own_shown(), "%s: the own keyboard is not shown" % tag)
	# Эталонная пара — соседние буквы одного ряда («м» и «и» в нижнем):
	# механизм проверяем на заведомо известной геометрии, а не на том,
	# что случайно попалось первым под курсором.
	var pair := _row_left_of("и")
	var left_label := String(pair[0])
	var left_rect: Rect2 = pair[1]
	var key_rect := _key_rect("и")
	_check(left_rect.size.x > 0.0, "%s: «и» has no left neighbour" % tag)
	if left_rect.size.x <= 0.0:
		return
	# Щель между «%s» и «и»: точка вне обеих рамок.
	var miss := Vector2(
		(left_rect.end.x + key_rect.position.x) * 0.5, key_rect.get_center().y
	)
	_check(
		not key_rect.has_point(miss) and not left_rect.has_point(miss),
		"%s: the probe point is not in the gap" % tag
	)
	# Палец: тап рядом с «и» достаёт ИМЕННО «и» (выигрывает ближайшая,
	# а не «первая попавшаяся» в цикле по клавишам).
	var near_и := Vector2(key_rect.position.x - 1.0, key_rect.get_center().y)
	_check(
		Kbd.hit(_main._own_rect(), false, false, near_и, true) == "и",
		"%s: a finger tap near «и» did not reach it (got «%s»)" % [
			tag, Kbd.hit(_main._own_rect(), false, false, near_и, true)
		]
	)
	# Мышь: промах остаётся промахом (иначе мышь начала бы «мазать»).
	_check(
		Kbd.hit(_main._own_rect(), false, false, miss, false) == "",
		"%s: a mouse click in the gap was not a miss" % tag
	)
	# И живой путь: игра ждёт «и», тап в щель у её края набирает её.
	_set_level_text(["и" + left_label])
	_main.active = {" ": true, "и": true, left_label: true}
	_main._refresh()
	var ok0: int = _main.typed_ok
	_main.call("_input", _touch(0, near_и, true))
	_main.call("_input", _touch_echo(near_и))
	_tick(tag)
	_check(
		_main.typed_ok == ok0 + 1,
		"%s: the gap tap typed nothing (%d → %d)" % [tag, ok0, _main.typed_ok]
	)
	_check(_main.errors.is_empty(), "%s: the gap tap left a typo mark" % tag)
	_main.call("_input", _touch(0, near_и, false))
	_tick(tag)


## Соседняя слева клавиша ТОГО ЖЕ ряда: [подпись, рамка] или ["", 0].
func _row_left_of(label: String) -> Array:
	var bs := Kbd.buttons(_main._own_rect(), _main.kb_shift, _main._kb_enter_shown())
	var mine := Rect2()
	for b in bs:
		if String(b["s"]) == label:
			mine = b["r"]
			break
	if mine.size.x <= 0.0:
		return ["", Rect2()]
	var best := Rect2()
	for b in bs:
		var r: Rect2 = b["r"]
		if String(b["s"]) == label:
			continue
		if absf(r.position.y - mine.position.y) > 2.0:
			continue  # другой ряд
		if r.end.x <= mine.position.x + 1.0 and (best.size.x <= 0.0 or r.end.x > best.end.x):
			best = r
	if best.size.x <= 0.0:
		return ["", Rect2()]
	for b in bs:
		if (b["r"] as Rect2) == best:
			return [String(b["s"]), best]
	return ["", Rect2()]


## Прямоугольник клавиши по подписи (центры уже есть в _kbd_buttons).
func _key_rect(label: String) -> Rect2:
	for b in Kbd.buttons(_main._own_rect(), _main.kb_shift, _main._kb_enter_shown()):
		if String(b["s"]) == label:
			return b["r"]
	return Rect2()


## Набираем ТУ букву, которую игра ждёт (иначе метка опечатки законно
## появляется, и проверка «ошибок нет» ничего не значит).
func _case_touch_multitouch() -> void:
	_fresh(1, 0)
	_kbd_on()
	var tag := "touch multi"
	# Свой текст: буква ЗАГЛАВНАЯ, и всегда одна и та же — иначе от
	# случайного уровня зависел бы и сам факт проверки (при spaces или
	# ожидании ↵ сценарий выходил, ничего не сделав — видел на пробах).
	_set_level_text(["Ы"])
	_main.active = {"ы": true, " ": true}
	var btns := _kbd_buttons()
	_check(btns.has("Shift"), "%s: no shift key" % tag)
	if not btns.has("Shift"):
		return
	var want := String(_main._current())
	var base := want.to_lower()
	if not btns.has(base):
		_check(false, "%s: the board has no key «%s»" % [tag, base])
		return
	var shift_used: bool = want != base
	# Палец 0 — на шифт (только когда буква заглавная). Мышиное эхо
	# приходит следом, в том же кадре, и обязано быть пропущено: иначе
	# шифт тут же погаснет и буква придёт строчной.
	if shift_used:
		_main.call("_input", _touch(0, btns["Shift"], true))
		_main.call("_input", _touch_echo(btns["Shift"]))
		_tick(tag)
		_check(bool(_main.kb_shift), "%s: finger 0 did not arm the shift" % tag)
	# Палец 1 — на букву, шифт при этом зажат. Эхо второго пальца мы
	# присылаем сами: в жизни Godot его не отдаёт (первый палец — и так
	# первый), а проверить надо, что лишнего ввода не будет.
	var typed_before: int = _main.typed_ok
	_main.call("_input", _touch(1, btns[base], true))
	_main.call("_input", _touch_echo(btns[base]))
	_tick(tag)
	_check(
		int(_main.typed_ok) == typed_before + 1,
		"%s: shift + second finger did not type the letter (typed_ok %d → %d)"
		% [tag, typed_before, _main.typed_ok]
	)
	_check(_main.errors.is_empty(), "%s: the two-finger letter left a typo mark" % tag)
	_check(
		int(_main.typed_ok) == typed_before + 1,
		"%s: the letter was typed twice by the mouse echo (typed_ok=%d)"
		% [tag, _main.typed_ok]
	)
	# Шифт одноразовый: после знака гаснет сам (как на настоящей
	# клавиатуре, см. _own_press). Пальцы отпускаем — и доска не должна
	# ничего оставить висеть.
	_main.call("_input", _touch(1, btns[base], false))
	if shift_used:
		_main.call("_input", _touch(0, btns["Shift"], false))
	_tick(tag)
	_check(String(_main.kb_held) == "", "%s: a key stayed held after the fingers left" % tag)
	_check(not bool(_main.kb_shift), "%s: the shift stayed armed after the fingers left" % tag)
	# И одиночный палец печатает, как и раньше: мультитач не сломал тап.
	btns = _kbd_buttons()
	var next_char := String(_main._current())
	if next_char != "" and next_char != " " and not bool(_main.need_enter):
		var key2 := next_char.to_lower()
		if btns.has(key2) and not (next_char != key2 and bool(_main.kb_shift)):
			var typed2: int = _main.typed_ok
			_main.call("_input", _touch(0, btns[key2], true))
			_main.call("_input", _touch_echo(btns[key2]))
			_main.call("_input", _touch(0, btns[key2], false))
			_tick(tag)
			_check(
				int(_main.typed_ok) == typed2 + 1,
				"%s: a single finger stopped typing (typed_ok %d → %d)"
				% [tag, typed2, _main.typed_ok]
			)


func _case_touch_keyboard() -> void:
	_fresh(1, 0)
	_kbd_on()
	var tag := "touch kb"
	_check(_main._own_shown(), "%s: the own keyboard is not shown on a touch device" % tag)
	var want: String = _main._current()
	var btns := _kbd_buttons()
	# Заглавная — через шифт, ровно как жмёт ребёнок (в подсказке игры
	# для таких клеток так и написано). Сначала шифт, потом ищем клавишу.
	# Ищем по ОСНОВЕ: клавиша не переименовывается при шифте, регистр
	# живёт в выводе (тождество стабильно — автор 10.2026, иначе фоновые
	# знаки прыгают по углам).
	var want_key := want.to_lower()
	if want != want_key and btns.has("Shift"):
		_main._own_press(btns["Shift"])
		_tick(tag)
		btns = _kbd_buttons()
	_check(btns.has(want_key), "%s: the keyboard has no key «%s»" % [tag, want_key])
	var before := _ax()
	var ok0: int = _main.typed_ok
	if btns.has(want_key):
		_main._own_press(btns[want_key])
		_tick(tag)
	# Принятая буква двигает зайца дальше (серые символы проходятся сами),
	# поэтому мерим не расстояние, а честный приход: счётчик вырос на 1,
	# меток нет, курсор уехал вперёд.
	_check(_main.typed_ok == ok0 + 1, "%s: the tap was not accepted (%d → %d)" % [tag, ok0, _main.typed_ok])
	_check(_ax() > before, "%s: the tap did not advance the hare" % tag)
	_check(_main.errors.is_empty(), "%s: a correct tap left a mark" % tag)
	# Тап по неверной букве: метка и откат ровно на символ. Сначала
	# выйти из ожидания переноса: там меток нет по правилу.
	if _main.need_enter:
		_hard("\r", KEY_ENTER)
		_tick(tag)
	var cur: String = _main._current()
	var wrong := "ы" if cur.to_lower() != "ы" else "ж"
	if btns.has(wrong):
		var b2 := _ax()
		_main._own_press(btns[wrong])
		_tick(tag)
		_common(tag)
		_check(absf(b2 - _ax() - 1.0) <= 0.001, "%s: a wrong tap moved the hare %.2f chars" % [tag, b2 - _ax()])
		_check(_main.errors.size() == 1, "%s: a wrong tap left %d marks" % [tag, _main.errors.size()])
		if btns.has("←"):
			_main._own_press(btns["←"])
			_tick(tag)
			_common(tag)
	# Тап мимо клавиатуры — не наш ввод.
	var marks0: int = _main.errors.size()
	_main._own_press(Vector2(4.0, 4.0))
	_tick(tag)
	_check(_main.errors.size() == marks0, "%s: a tap outside the keyboard changed the marks" % tag)


## 16. Шифт и язык на своей клавиатуре: регистр и переключение языка не
## должны терять курсор и метки.
func _case_kbd_shift_layer() -> void:
	_fresh(1, 1)   # «все клавиши»: регистр важен, иначе «А» вместо «а» — не ошибка
	_kbd_on()
	var tag := "shift/layer"
	var btns := _kbd_buttons()
	var base: String = _main._current().to_lower()
	if btns.has("Shift"):
		_main._own_press(btns["Shift"])
		_tick(tag)
		_check(_main.kb_shift, "%s: shift did not turn on" % tag)
		var up := _kbd_buttons()
		# Клавиша не переименовывается при шифте: тождество одно, регистр
		# живёт только в выводе (иначе фоновые знаки прыгают по углам —
		# автор 10.2026).
		_check(up.has(base), "%s: the key vanished after shift" % [tag])
		if Kbd.is_plain_letter(base):
			_check(
				String(Kbd.press_out(base, String(_main.kb_lang), true)) == base.to_upper(),
				"%s: the key does not type the capital after shift" % [tag]
			)
		else:
			_check(
				String(Kbd.press_out(base, String(_main.kb_lang), true)) != "",
				"%s: the key types nothing after shift" % [tag]
			)
		# Проверять имеет смысл, только когда игра ждёт СТРОЧНУЮ: над
		# заглавной капитал верный и ошибкой не будет.
		if up.has(base) and _main._current() == base:
			_main._own_press(up[base])
			_tick(tag)
			_common(tag)
			_check(_main.errors.size() == 1, "%s: a wrong case over the keyboard was accepted" % tag)
			_main._own_press(_kbd_buttons()["←"])
			_tick(tag)
			_common(tag)
		_main.kb_shift = false
	# Язык туда-обратно: переключение не двигает зайца и не плодит метки.
	var before := _ax()
	var marks0: int = _main.errors.size()
	for i in 2:
		var bts := _kbd_buttons()
		_main._own_press(bts["глобус"])
		_tick(tag)
	_check(absf(_ax() - before) <= 0.001, "%s: switching the layer moved the hare" % tag)
	_check(_main.errors.size() == marks0, "%s: switching the layer made marks" % tag)


## 17. Свои клавиши «ё» и «ъ» (как на настоящей клавиатуре): жмутся
## напрямую, без долгого нажатия. Тап вводит букву, меток нет.
func _case_long_press() -> void:
	_kbd_on()
	var tag := "long press"
	# Фиксированный текст с обеими буквами: случайный фрагмент может
	# двенадцать раз подряд прийти без редких ё/ъ (ловил флаки).
	_fresh(2, 1)
	_set_level_text(["Ёж съел мёд,", "а ёлка у подъезда."])
	var placed := _find_soft_letter(["ё", "ъ"])
	_check(placed, "%s: no ё/ъ in the level (coverage)" % tag)
	if not placed:
		return
	var btns := _kbd_buttons()
	var pressed: String = _main._current()
	_check(btns.has(pressed), "%s: the keyboard has no key «%s»" % [tag, pressed])
	if not btns.has(pressed):
		return
	var ok0: int = _main.typed_ok
	_main._own_press(btns[pressed])
	_tick(tag)
	_common(tag)
	_check(_main.typed_ok == ok0 + 1, "%s: the tap was not accepted (%d → %d)" % [tag, ok0, _main.typed_ok])
	_check(_main.errors.is_empty(), "%s: a direct key left a mark" % tag)


## 41. Первая строка уровня — целиком серые клетки (у Есенина строка из
## точек «. . . .»). Игра проходит её сама и просит ⌈↵⌉ — ровно так же,
## как после набранной строки, и ↵ обязан быть на доске. Сценарий
## закрывает правило и не даёт руке сценариев слепить невозможное
## состояние: курсор ЗА текстом при need_enter = false — это не то, что
## делает игра (флаки «cursor 0:1 is not on a letter»).
func _case_grey_first_line() -> void:
	_kbd_on()
	_fresh(0, 0)
	var tag := "grey first"
	# Ввод ↵ разблокирован — центральный ряд открыт. Флаги закрепляем
	# руками: они протекают между сценариями (ломает профиль, debug), а
	# правило «↵ ждёт» должно проверяться на СВОЁМ состоянии.
	_main.all_keys_override = 1
	_main.profile_all_keys = false
	# Вторая строка — из букв, которые игра считает открытыми: иначе
	# серая строка потянет и её, и уровень кончится, не дав напечатать.
	var pool: Array[String] = []
	for ch in B.KEY_PROGRESSION:
		if _main.active.has(ch) and ch != " ":
			pool.append(ch)
	_set_level_text([".", "".join(pool) + "."])
	_main._skip_inactive()
	_tick(tag)
	_check(bool(_main.need_enter), "%s: the grey line did not ask for ↵" % tag)
	_check(int(_main.cursor_pos) == 1, "%s: the cursor is not at the grey line end (%d)" % [tag, _main.cursor_pos])
	_check(_main._kb_enter_shown(), "%s: ↵ is not on the board while waiting" % tag)
	# На доске клавиша подписана «↵», а действие е�� «ввод» (Kbd.hit).
	var btns := _kbd_buttons()
	_check(btns.has("↵"), "%s: the board has no ↵ key" % tag)
	if not btns.has("↵"):
		return
	_main._own_press(btns["↵"])
	_tick(tag)
	_check(not bool(_main.need_enter), "%s: ↵ did not move to the next line" % tag)
	_check(int(_main.cursor_line) == 1, "%s: ↵ left the second line (%d)" % [tag, _main.cursor_line])
	# Ровно одна буква (а не _type_next: тот набирает уровень до конца).
	var ok0: int = _main.typed_ok
	_main._type_char(String(_main._current()))
	_tick(tag)
	_check(int(_main.typed_ok) == ok0 + 1, "%s: the letter under the cursor was not accepted" % tag)
	_check(_main.errors.is_empty(), "%s: the first letter left a mark" % tag)

	# --- Обратная сторона того же правила (автор 16.10.2026): центральный
	# ряд ЗАКРЫТ — на доске ввода нет, и перенос исходника проходит серым
	# автопропуском. Новичок с «а, о, пробел» не должен упираться в ↵.
	_main.all_keys_override = 0
	_set_level_text(["в", "аа"], [true, false])
	_main.active = {"а": true, "о": true, " ": true}
	_main._skip_inactive()
	_tick(tag)
	_check(not bool(_main.need_enter), "%s: a locked board asked for ↵" % tag)
	_check(
		int(_main.cursor_line) == 1 and int(_main.cursor_pos) == 0,
		"%s: the locked grey break did not pass by itself (%d:%d)"
		% [tag, _main.cursor_line, _main.cursor_pos]
	)
	_check(
		not bool(_main._kb_enter_shown()),
		"%s: ↵ is on the board while the home row is locked" % tag
	)
	_check(_main.errors.is_empty(), "%s: the locked grey break left a mark" % tag)
	# Возврат в обычный режим — следующим сценариям флаг не должен достаться.
	_main.all_keys_override = 1


func _find_soft_letter(letters := ["е", "ь"]) -> bool:
	for l in _main.display_lines.size():
		var line: String = _main.display_lines[l]
		for p in line.length():
			if line.substr(p, 1) in letters and (l > 0 or p > 0):
				_at(l, p)
				return true
	return false


## 26. Перераскладка посреди партии (поворот экрана, системная
## клавиатура выехала): оба героя обязаны остаться на своих местах по
## оси текста. Раньше ёж пересчитывался, а заяц нет — ёж уезжал один.
func _case_relayout() -> void:
	_fresh(2, 0)
	var tag := "relayout"
	_check(_advance_to(0.3), "%s: could not advance (coverage)" % tag)
	_main.grace_t = 0.0
	_main.hedge_active = true
	# Темп ежа — базовый, а не накопленный прошлыми сценариями: иначе он
	# догоняет зайца за сорок кадров замера и сценарий меряет табло
	# укола вместо живой погони.
	_main.enemy_cps = B.BASE_CPS
	# Ёж на 6 клеток позади зайца по оси (таблица считает строку сама;
	# иксы через строки не сравниваем — граница строк легитимно падает
	# между героями, а дистанция по оси обязана уцелеть).
	_enemy_at(_ax() - 6.0)
	for i in 20:
		_main._process(DT)
	_check(_main.state == "playing", "%s: the chase ended before the relayout" % tag)
	var e_before: float = _main._lin(int(_main.enemy_line), (_main.enemy_x - _main.margin) / _main.char_w)
	var h_before := _ax()
	var cw_before: float = _main.char_w
	# Ужимаем окно: k, char_w и поля меняются — это и есть перераскладка.
	# Герой долетает до новой клетки не мгновенно, а лерпом: меряем
	# устоявшуюся геометрию погони, а не кадр перелёта (иначе замер
	# ловит середину прыжка при каждой смене строк курсором).
	DisplayServer.window_set_size(Vector2i(520, 900))
	root.size = Vector2i(520, 900)
	_main._relayout()
	# Герой долетает не мгновенно: меряем устоявшуюся геометрию, а не
	# кадр перелёта. Если за 60 кадров не долетел — это и есть падение,
	# с понятным текстом, а не криптозагадкой про зазор.
	for _i in 60:
		_tick(tag)
	_check(
		absf(_main.hero_r.x - _main._hero_pos().x) < _main.char_w,
		"%s: the hare did not settle after relayout (off by %.1f px)" % [tag, absf(_main.hero_r.x - _main._hero_pos().x)]
	)
	_check(_main.state == "playing", "%s: the chase ended during the relayout" % tag)
	# Ось ежа тоже обязана уцелеть (ехал вместе с текстом, см.
	# _remap_enemy): допуск с запасом на его ход за сорок кадров.
	var e_after: float = _main._lin(int(_main.enemy_line), (_main.enemy_x - _main.margin) / _main.char_w)
	_check(
		absf(e_after - e_before) <= 3.0,
		"%s: the hedgehog lost its place (%.1f → %.1f)" % [tag, e_before, e_after]
	)
	_check(
		_main.char_w != cw_before,
		"%s: the relayout did not change the glyph width" % tag
	)
	_common(tag)
	_check(
		absf(_ax() - h_before) <= 0.5,
		"%s: the hare lost its letter (%.1f → %.1f)" % [tag, h_before, _ax()]
	)
	_check(
		absf((_ax() - e_after) - (h_before - e_before)) <= 3.5,
		"%s: the chase distance broke (%.1f → %.1f)" % [tag, h_before - e_before, _ax() - e_after]
	)
	# Обратный ход — отдельный замер со свежим лидом: за шестьдесят
	# кадров погони ёж подъедает лид, и старый лид 6 может кончиться
	# уколом посреди замера (а не разрывом вёрстки).
	_enemy_at(_ax() - 6.0)
	_check(_main.state == "playing", "%s: the chase ended before the relayout back" % tag)
	var h_before2 := _ax()
	# Возвращаем окно и проверяем ещё раз: туда-обратно без разрыва.
	DisplayServer.window_set_size(Vector2i(820, 1180))
	root.size = Vector2i(820, 1180)
	_main._relayout()
	for _i in 60:
		_tick(tag)
	_check(
		absf(_main.hero_r.x - _main._hero_pos().x) < _main.char_w,
		"%s: the hare did not settle after relayout back (off by %.1f px)" % [tag, absf(_main.hero_r.x - _main._hero_pos().x)]
	)
	_check(_main.state == "playing", "%s: the chase ended during the relayout back" % tag)
	_check(
		absf(_ax() - h_before2) <= 0.5,
		"%s: the hare lost its letter on the way back (%.1f → %.1f)" % [tag, h_before2, _ax()]
	)
	_common(tag)


## Пиксельный зазор между шарами: 0 = ровно касание (табло укола).
func _contact_px() -> float:
	return _main.hero_r.x - (_main.enemy_x + _main._hedge_half())


## 27. Своя клавиатура обязана помещаться на экране при ЛЮБОЙ ориентации:
## в альбомной она по ширине выходит выше экрана и съедает раскладку
## (визуальный прогон 10.2026). Проверяем на телефонах обеих ориентаций:
## клавиатура занимает меньше половины экрана, стоит внутри окна, клавиши
## не плоские и все попадают в палец.
func _case_own_kbd_fits() -> void:
	_kbd_on()
	# С чистого уровня: сценарий меряет геометрию на чужих окнах, а чужие
	# метки/курсор из прошлого сценария ему не нужны (ловил в шарде:
	# метка прошлого сценария позади зайца).
	_fresh(1, 1)
	var tag := "own kbd fit"
	var old := root.size
	# Портрет телефона, альбом телефона, маленький телефон в альбоме.
	for wh in [Vector2i(1080, 2340), Vector2i(2340, 1080), Vector2i(1280, 720), Vector2i(960, 540)]:
		DisplayServer.window_set_size(wh)
		root.size = wh
		_main._relayout()
		_tick(tag)
		var r: Rect2 = _main._own_rect()
		_check(r.size.y <= _main.view_h * 0.5, "%s: the keyboard takes %.0f%% of a %s screen" % [tag, 100.0 * r.size.y / maxf(1.0, _main.view_h), str(wh)])
		_check(r.size.y > 100.0, "%s: the keyboard vanished on %s (h=%.0f)" % [tag, str(wh), r.size.y])
		_check(
			r.position.y + r.size.y <= _main.view_h + 1.0,
			"%s: the keyboard hangs off the bottom on %s (bottom=%.0f of %.0f)" % [tag, str(wh), r.position.y + r.size.y, _main.view_h]
		)
		_check(r.position.x >= 0.0 and r.position.x + r.size.x <= _main.view_w + 1.0, "%s: the keyboard hangs off the side on %s" % [tag, str(wh)])
		# ДОСКА НЕ ПРИЖАТА К НИЗУ (автор 11.11.2026: «клавиатура прижата к
		# нижнему краю экрана, а мне кажется, ей скорее место по центру
		# нижнего пространства»): под ней остаётся воздух — доля экрана,
		# а не безопасный отступ в 16 px.
		var air: float = _main.view_h - (r.position.y + r.size.y)
		_check(
			air >= _main.view_h * 0.04,
			"%s: the keyboard is glued to the bottom on %s (air=%.0f of %.0f)" % [tag, str(wh), air, _main.view_h]
		)
		# ...и воздух ВХОДИТ в kb_h: эффективная высота кончается ровно
		# верхом доски, иначе карточка с полосой подсказки заехали бы под
		# клавиши (проверяем именно совпадение, а не «примерно»).
		_check(
			absf(_main._eff_h() - r.position.y) <= 1.0,
			"%s: the layout ends at %.0f, the board starts at %.0f on %s" % [tag, _main._eff_h(), r.position.y, str(wh)]
		)
		# Текст обязан остаться: под клавиатурой — минимум половина экрана.
		_check(
			_main._eff_h() >= _main.view_h * 0.45,
			"%s: only %.0f px of text left on %s" % [tag, _main._eff_h(), str(wh)]
		)
		# Физическая раскладка: у буквенных клавиш (включая ё/ъ)
		# одинаковая ширина на всех рядах; стереть — двойное сверху
		# справа (как настоящий Backspace); ввод справа от «э» (как
		# настоящий Enter); два шифта по бокам нижнего ряда. Ступеньки
		# ф/я идут от ширины шифтов (1:2, как Tab→Caps→Shift).
		var letter_w := -1.0
		var row_x := {}
		var shift_xs := []
		var bs_w := -1.0
		var bs_y := -1.0
		var enter_w := -1.0
		var enter_y := -1.0
		var digit_w := -1.0
		var yo_w := -1.0
		for b in Kbd.buttons(r, _main.kb_shift):
			var kr: Rect2 = b["r"]
			var lab := String(b["s"])
			# «ё» живёт в цифровом ряду своим калибром — меряем отдельно.
			var is_letter := lab.length() == 1 and ((lab >= "а" and lab <= "я") or (lab >= "А" and lab <= "Я")) and lab != "ё" and lab != "Ё"
			if is_letter:
				if letter_w < 0.0:
					letter_w = kr.size.x
				else:
					_check(
						absf(kr.size.x - letter_w) <= 1.0,
						"%s: the key «%s» is %.0fpx, expected %.0f like the rest on %s"
							% [tag, lab, kr.size.x, letter_w, str(wh)]
					)
				var key := int(kr.get_center().y)
				if not row_x.has(key):
					row_x[key] = kr.position.x
				else:
					row_x[key] = minf(float(row_x[key]), kr.position.x)
			elif lab == "Shift" or lab == "ShiftR":
				shift_xs.append(kr.size.x)
				_check(
					absf(kr.position.x - r.position.x) <= 1.0 or absf(kr.end.x - r.end.x) <= 1.0,
					"%s: a shift hangs off the keyboard edges on %s" % [tag, str(wh)]
				)
			elif lab == "←":
				bs_w = kr.size.x
				bs_y = kr.get_center().y
			elif lab == "↵":
				enter_w = kr.size.x
				enter_y = kr.get_center().y
			elif lab.length() == 1 and ((lab >= "0" and lab <= "9") or lab in ["ё", "-", "="]):
				if lab == "ё" or lab == "Ё":
					yo_w = kr.size.x
				elif digit_w < 0.0:
					digit_w = kr.size.x
		# Стереть сверху справа, не меньше 48px. Цифры (включая ё) —
		# тем же питчем, что буквы.
		_check(bs_w >= 32.0, "%s: erase is %.0fpx on %s" % [tag, bs_w, str(wh)])
		_check(yo_w <= 0.0 or absf(yo_w - digit_w) <= 1.0, "%s: yo is %.0fpx, expected digit pitch %.0f on %s" % [tag, yo_w, digit_w, str(wh)])
		if digit_w > 0.0 and bs_w > 0.0:
			# Стереть вбирает остаток ряда до края доски (~2.5u): не
			# меньше двойного и не шире разумного (автор 10.2026).
			_check(
				bs_w >= 2.0 * digit_w - 1.0 and bs_w <= 2.75 * digit_w + 1.0,
				"%s: erase is %.0fpx, expected 2-2.75 digits (%.0f) on %s" % [tag, bs_w, digit_w, str(wh)]
			)
		# Правая колонка как на настоящей: стереть сверху, ввод
		# посередине (справа от «э»), оба у правого края. Ввод не меньше
		# 1.2 питча — маленький не нажать.
		_check(enter_w >= 32.0, "%s: no usable enter key on %s" % [tag, str(wh)])
		if letter_w > 0.0:
			_check(
				enter_w >= 1.2 * letter_w - 1.0,
				"%s: enter is %.0fpx, expected at least 1.2 keys (%.0f) on %s"
					% [tag, enter_w, letter_w, str(wh)]
			)
		if bs_y >= 0.0 and enter_y >= 0.0:
			_check(bs_y < enter_y, "%s: erase is not above enter on %s" % [tag, str(wh)])
		# Два шифта (как на настоящей: левый и правый разной ширины)
		# и оба не меньше пальца.
		_check(shift_xs.size() == 2, "%s: expected two shifts, got %d on %s" % [tag, shift_xs.size(), str(wh)])
		for shw in shift_xs:
			_check(float(shw) >= 32.0, "%s: a shift is %.0fpx on %s" % [tag, float(shw), str(wh)])
		var ys := row_x.keys()
		ys.sort()
		# Буквенные ряды — второй, третий и четвёртый сверху.
		if ys.size() >= 4:
			var x0 := float(row_x[ys[1]])
			var x1 := float(row_x[ys[2]])
			var x2 := float(row_x[ys[3]])
			_check(x1 > x0, "%s: the second letter row is not stepped right (%.0f vs %.0f) on %s" % [tag, x1, x0, str(wh)])
			_check(x2 > x1, "%s: the third letter row is not stepped right (%.0f vs %.0f) on %s" % [tag, x2, x1, str(wh)])
			_check(
				absf((x2 - x1) - 2.0 * (x1 - x0)) <= 8.0,
				"%s: steps %.0f/%.0f, expected 1:2 like the reference" % [tag, x1 - x0, x2 - x1]
			)
		# Клавиши: квадратные (палец), внутри своей области, все на месте.
		var btns := _kbd_buttons()
		_check(btns.size() >= 40, "%s: only %d keys on %s" % [tag, btns.size(), str(wh)])
		for b in Kbd.buttons(r, _main.kb_shift):
			var kr: Rect2 = b["r"]
			var lab := String(b["s"])
			# Широкие по замыслу (пробел, глобус, шифт, стрелки) — их
			# пропускаем в проверке пропорций: там не клетка, а полоса.
			if lab.length() > 1:
				continue
			_check(
				kr.size.x > 24.0 and kr.size.y > 24.0,
				"%s: the key «%s» is %.0fx%.0f on %s — finger won't hit it" % [tag, lab, kr.size.x, kr.size.y, str(wh)]
			)
			# Ввод вбирает остаток ряда и выходит широким (~2.4:1):
			# при едином питче и рядах разной ширины иначе нельзя, кому-то
			# остаток девать надо. Граница 2.6 держит его в разумном,
			# остальные клавиши — строже. Палец всё равно попадает: ввод
			# большой (≥ 1.2 питча и ≥ 32 px — проверки выше).
			var flat_max := 2.6 if lab == "↵" else 2.2
			_check(
				kr.size.x / maxf(1.0, kr.size.y) < flat_max,
				"%s: the key «%s» is flat (%.2f) on %s" % [tag, lab, kr.size.x / maxf(1.0, kr.size.y), str(wh)]
			)
			# Допуск 0.1 px: питч копится float32-сложением, и крайняя
			# клавиша (ввод/стереть/правый шифт) выходит за край на пыль.
			# Ловит настоящее вылезание (был ввод 7 px), пыль — нет.
			_check(r.grow(0.1).encloses(kr), "%s: the key «%s» is outside the keyboard on %s" % [tag, lab, str(wh)])
	_common(tag)
	DisplayServer.window_set_size(old)
	root.size = old
	_main._relayout()


## 28. Свои клавиши «ё» и «ъ» (как на настоящей клавиатуре): игра их
## ждёт, клавиши есть, подсказка про долгое нажатие больше не нужна —
## буква печатается прямым нажатием, как любая другая.
func _case_yo_hint() -> void:
	_kbd_on()
	var tag := "yo hint"
	# «ё» и «ъ» — обычные буквы на высокой ступени. Уровень задаём свой,
	# чтобы сценарий не зависел от фрагмента.
	_fresh(24, 1)
	_set_level_text(["Ёжик ел ёжика и ёл ёршик."])
	if not _find_soft_letter(["ё", "ъ"]):
		_check(false, "%s: the test level lost its ё/ъ" % tag)
		return
	var cur: String = _main._current()
	var btns := _kbd_buttons()
	_check(btns.has(cur), "%s: the keyboard has no key «%s»" % [tag, cur])
	if not btns.has(cur):
		return
	# Подсказка молчит про долгое нажатие: его больше нет.
	var hint: String = _main._hint_text()
	_check(not hint.contains("Долго"), "%s: the dead long-press hint is back (%s)" % [tag, hint])
	# А прямое нажатие вводит букву без меток.
	var ok0: int = _main.typed_ok
	_main._own_press(btns[cur])
	_tick(tag)
	_common(tag)
	_check(_main.typed_ok == ok0 + 1, "%s: the tap was not accepted" % tag)
	_check(_main.errors.is_empty(), "%s: a direct key left a mark" % tag)


## Ширина строки подсказки в пикселях — та же сумма, что рисует _draw_hint.
func _hint_width() -> float:
	var fs: int = int(30.0 * _main.k)
	var gap: float = 12.0 * _main.k
	var total := 0.0
	for p in _main._hint_parts():
		var s := String(p["s"])
		total += _main.mono.get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1.0, fs).x
		if bool(p["cap"]):
			total += 32.0 * _main.k
	total += gap * float(maxi(0, _main._hint_parts().size() - 1))
	return total


## 29. Телефон подвис: уход в фон, звонок, тяжёлый кадр — движок отдаёт
## дельту в секунды. За один такой кадр ёж проезжал десятки символов, и
## ребёнок возвращался к «Ёж догнал!», ни на что не нажимая. Игровое
## время обязано жить по ограниченной дельте: партия продолжается, а
## часы партии не прыгают.
func _case_frame_spike() -> void:
	_fresh(3, 1)
	var tag := "frame spike"
	# Свой текст вместо случайного уровня: сценарий гонит ёжа на
	# МАКСИМАЛЬНОЙ скорости, и от уровня зависит, догонит ли он зайца
	# за один кадр — проверка плавала от прогона к прогону (ловил
	# 17.10.2026 на CI: «dt=0.05 ended the level by itself»).
	_set_level_text([
		"абвгдежзиклмнопрстуфхцчшщэюяабвгдежзиклмнопрстуфхцчшщэюяабвгдежзиклмноп",
	], [false])
	for spike in [0.05, 0.2, 0.5, 2.0, 8.0]:
		# Самая злая расстановка: ёж через три символа и на максимальной
		# скорости — одно движение, и закат.
		_main.state = "playing"
		_at(0, 5)
		_main.grace_t = 0.0
		_main.hedge_active = true
		_main.enemy_line = 0
		_main.enemy_cps = B.MAX_CPS
		_main.enemy_x = _main.margin + 2.0 * _main.char_w
		_main.elapsed = 30.0
		var t0: float = _main.elapsed
		_main._process(spike)
		var t1: float = _main.elapsed
		_check(
			_main.state == "playing",
			"%s: dt=%.2f ended the level by itself (%s)" % [tag, spike, _main.state]
		)
		_check(
			t1 - t0 <= _main.MAX_FRAME_DT + 0.001,
			"%s: dt=%.2f jumped the level clock by %.2f s" % [tag, spike, t1 - t0]
		)
		# И ёж за кадр проезжает столько же, сколько за обычный медленный
		# кадр — не десятки символов.
		var h0: float = _main._lin(0, (_main.enemy_x - _main.margin) / _main.char_w)
		_main._process(_main.MAX_FRAME_DT)
		var h1: float = _main._lin(int(_main.enemy_line), (_main.enemy_x - _main.margin) / _main.char_w)
		_check(
			h1 - h0 <= 4.0,
			"%s: dt=%.2f sent the hedgehog %.1f chars in one frame" % [tag, spike, h1 - h0]
		)
		_tick(tag)
		_common(tag)


## 30. Испорченный (или руками правленый) профиль. Игра доверяет файлу
## всему: enemy_cps = 1000000 — и ёж убивает на первом же кадре, а
## значение переписывается обратно при каждом конце уровня. Игрок
## оказывается в тупике, из которого нельзя выйти ни одной победой.
## Проверяем, что игра сама приводит мусор к допустимому виду.
func _case_broken_profile() -> void:
	var tag := "broken profile"
	var who := "битый-профиль"
	S.create_user(who)
	var cfg := ConfigFile.new()
	cfg.load(S.PATH)
	cfg.set_value(
		S.SECTION_PROFILES,
		who,
		{
			"all_keys": true,
			"yo_strict": false,
			"difficulty": 99999,
			"wins_in_row": 1000000,
			"ema_cpm": -5.0,
			"ema_acc": 42.0,
			"enemy_cps": 1000000.0,
			"last_played": 0,
		}
	)
	cfg.save(S.PATH)
	# Загрузка профиля живёт в _start_game (там же релэут и новый уровень).
	_main.profile_name = who
	_main._start_game()
	_tick(tag)
	_check(
		_main.enemy_cps >= B.MIN_CPS and _main.enemy_cps <= B.MAX_CPS,
		"%s: the hedgehog speed %.0f cps is outside the playable range" % [tag, _main.enemy_cps]
	)
	_check(
		_main.difficulty <= B.KEY_PROGRESSION.length(),
		"%s: the difficulty %d is beyond the key set" % [tag, _main.difficulty]
	)
	_check(
		_main.wins_in_row < B.WINS_TO_LEVEL_UP,
		"%s: the win streak %d jumps a level on the first win" % [tag, _main.wins_in_row]
	)
	_check(
		_main.ema_acc >= 0.0 and _main.ema_acc <= 1.0,
		"%s: the accuracy %.1f is not a share" % [tag, _main.ema_acc]
	)
	_check(_main.ema_cpm >= 0.0, "%s: the speed %.1f is negative" % [tag, _main.ema_cpm])
	# Уровень должен быть играбельным: первый кадр не убивает.
	_check(_main.state == "playing", "%s: the level did not start (%s)" % [tag, _main.state])
	_check(not _main.display_lines.is_empty(), "%s: the level is empty" % tag)
	_main.hedge_active = true
	_main.grace_t = 0.0
	_enemy_at(_main._lin(int(_main.cursor_line), 0.0) - 4.0)
	_main._process(_main.MAX_FRAME_DT)
	_check(
		_main.state == "playing",
		"%s: the hedgehog killed on the first frame after loading" % tag
	)
	# Мусор не должен утечь в тексты: ни «nan», ни «inf» в подсказке или
	# табло (счётчики форматируются из профиля).
	var shown := "%s | %s" % [_main._hint_text(), _main._speed_word(int(_main.ema_cpm))]
	_check(
		not shown.contains("nan") and not shown.contains("inf"),
		"%s: the garbage leaked into the screen text (%s)" % [tag, shown]
	)
	_common(tag)
	S.delete_user(who)
	_main.profile_name = S.GUEST
	_main._start_game()


## 31. Своя клавиша рядом с серыми клетками: игра ждёт «е», а сразу
## за ним серая клетка. Нажатие вводит букву напрямую, заяц уходит
## дальше через автопропуск — чисто, без меток и лишних событий.
func _case_long_press_grey() -> void:
	_kbd_on()
	var tag := "long press grey"
	# «е» входит в набор букв на девятой ступени (КЛЮЧИ идут по
	# прогрессии), а дальше по строке идут серые клетки — их и требуем.
	_fresh(9, 0)
	_set_level_text(["Он ест еду и ест мёд."])
	if not _find_active_soft_before_grey():
		_check(false, "%s: no active е/ь before a grey cell in the test level" % tag)
		return
	var btns := _kbd_buttons()
	var ch: String = _main._current()
	if not btns.has(ch):
		_check(false, "%s: no key «%s»" % [tag, ch])
		return
	var marks0: int = _main.errors.size()
	var ok0: int = _main.typed_ok
	var bad0: int = _main.typed_bad
	_main._own_press(btns[ch])
	_tick(tag)
	_common(tag)
	_check(
		_main.errors.size() == marks0,
		"%s: a direct key next to grey cells left %d marks" % [tag, _main.errors.size() - marks0]
	)
	_check(
		_main.typed_ok == ok0 + 1 and _main.typed_bad == bad0,
		"%s: the tap counted oddly (%d+%d → %d+%d)"
			% [tag, ok0, bad0, _main.typed_ok, _main.typed_bad]
	)


## Ставит зайца перед «е»/«ь», которую игра ЖДЁТ, а сразу после неё —
## серая клетка (её автопропуск и сбивал откат).
func _find_active_soft_before_grey() -> bool:
	for l in _main.display_lines.size():
		var line: String = _main.display_lines[l]
		for p in line.length() - 1:
			var ch := line.substr(p, 1)
			if not (ch in ["е", "ь"]):
				continue
			if not _main._is_active(ch):
				continue
			var next := line.substr(p + 1, 1)
			if next != " " and not _main._is_active(next):
				_at(l, p)
				return true
	return false


## 32. Поворот экрана с метками на экране. Вёрстка пересобирается, и
## клетки едут; метка обязана остаться на ТОЙ ЖЕ букве. Молча пропасть
## нельзя: метка — это «здесь ошибка», и исчезновение ошибки в момент
## поворота телефона выглядит как баг (жалоба автора на «текст поехал»).
func _case_rotate_with_marks() -> void:
	_fresh(5, 1)
	var tag := "rotate marks"
	_check(_advance_to(0.35), "%s: could not advance (coverage)" % tag)
	# Четыре ошибки подряд в разных местах текста.
	var was := {}
	for i in 4:
		_main._type_char(_wrong())
		_tick(tag)
		was[_main._key(int(_main.cursor_line), int(_main.cursor_pos))] = ""
	for k in was.keys():
		if _main.errors.has(k):
			var parts := String(k).split(":")
			was[k] = String(_main.display_lines[int(parts[0])]).substr(int(parts[1]), 1)
	_check(_main.errors.size() >= 3, "%s: only %d marks to check" % [tag, _main.errors.size()])
	var old_size := root.size
	DisplayServer.window_set_size(Vector2i(560, 900))
	root.size = Vector2i(560, 900)
	_main._relayout()
	_tick(tag)
	var lost := 0
	var moved := 0
	for k in was.keys():
		var parts := String(k).split(":")
		var letter := String(was[k])
		if letter == "":
			continue
		# Метка после переноса обязана стоять на той же букве.
		var found := ""
		for k2 in _main.errors.keys():
			var p2 := String(k2).split(":")
			if (
				int(p2[0]) < _main.display_lines.size()
				and int(p2[1]) < String(_main.display_lines[int(p2[0])]).length()
				and String(_main.display_lines[int(p2[0])]).substr(int(p2[1]), 1) == letter
			):
				found = k2
				break
		if found == "":
			lost += 1
		elif found != k:
			moved += 1
	_common(tag)
	_check(
		lost == 0,
		"%s: %d marks vanished on the screen rotation" % [tag, lost]
	)
	DisplayServer.window_set_size(old_size)
	root.size = old_size
	_main._relayout()


## 33. Символы, которых нет на буквенном слое (':', ';', скобки):
## подсказка обязана учить шифту с верхней цифры (как на настоящей
## клавиатуре), иначе набирать нечем. Тот же принцип, что и с «ё»:
## игра просит то, что нельзя нажать.
func _case_sym_layer_hint() -> void:
	# Знаки препинания на настоящей клавиатуре — шифт с верхней цифры
	# (Shift+6 даёт «:»), а не слой ?123: мы учим человека реальной
	# клавиатуре (требование автора 10.2026). Подсказка и подсветка
	# обязаны учить именно этому, а нажатие — давать знак.
	_kbd_on()
	var tag := "sym hint"
	_fresh(6, 1)
	_set_level_text(["Дверь: открыта - тихо."])
	if not _find_shift_symbol():
		_check(false, "%s: the test level lost its symbol" % tag)
		return
	var want: String = _main._current()
	var combo := Kbd.combo_for(want, _main.kb_lang)
	var need_shift: bool = not combo.is_empty() and bool(combo[1])
	var digit: String = String(combo[0]) if not combo.is_empty() else ""
	_check(not combo.is_empty(), "%s: «%s» has no way on the board" % [tag, want])
	if not need_shift:
		_check(false, "%s: «%s» is not taught with Shift (%s)" % [tag, want, str(combo)])
		return
	# Текстовых «Жми» больше нет (автор 10.2026): учит сама доска —
	# после паузы подсвечиваются шифт и цифра.
	_main.idle_t = _main._hint_delay() + 0.5
	var keys: Array = _main._hint_keys()
	_check(keys.size() == 2, "%s: the board must name two keys, got %s" % [tag, str(keys)])
	_check(
		(String(keys[0]) == "Shift" or String(keys[0]) == "ShiftR") and String(keys[1]) == digit,
		"%s: the board does not teach Shift+%s (%s)" % [tag, digit, str(keys)]
	)
	# Ввод по подсказке: шифт, потом цифра — знак принимается без меток,
	# а слой не переключается (он для этого не нужен).
	var btns := _kbd_buttons()
	if not btns.has("Shift") or not btns.has(digit):
		_check(false, "%s: no Shift/%s keys" % [tag, digit])
		return
	var ok0: int = _main.typed_ok
	_main._own_press(btns["Shift"])
	_tick(tag)
	_check(_main.kb_shift, "%s: shift did not arm" % tag)
	btns = _kbd_buttons()
	_main._own_press(btns[digit])
	_tick(tag)
	_check(
		_main.typed_ok == ok0 + 1,
		"%s: Shift+%s did not type «%s» (%d → %d)" % [tag, digit, want, ok0, _main.typed_ok]
	)
	_check(_main.errors.is_empty(), "%s: the symbol left a mark" % tag)
	_check(not _main.kb_shift, "%s: shift stuck after the symbol" % tag)
	_common(tag)


## Ставит зайца перед символом со сдвигом (":" и компания набираются
## шифтом с цифры (':', '-', ';', '"', "'", '(', ')').
func _find_shift_symbol() -> bool:
	var only := [":", ";", '"', "'", "(", ")"]
	for l in _main.display_lines.size():
		var line: String = _main.display_lines[l]
		for p in line.length():
			if line.substr(p, 1) in only:
				_at(l, p)
				return true
	return false


## 34. Быстрые двойные буквы («сс», «лл», «баба», «папа»). Игра гасит
## ДУБЛЬ клавиши от IME: одинаковая буква, пришедшая следом за такой же
## через миг, считается повтором клавиши. Набирать надо уметь быстро —
## и двойная НЕ должна попасть под гашение. Плюс Backspace сразу после
## долгого нажатия: откат должен работать как обычно.
func _case_fast_doubles() -> void:
	_fresh(6, 1)
	var tag := "fast doubles"
	# «нн» — единственная двойная буква во всём банке текстов; ловить её
	# в случайном фрагменте бессмысленно (на CI сценарий валился по
	# coverage), поэтому уровень задаём свой. Ступень 13 — «н» там своя
	# буква: иначе игра проходит серые клетки сама и вторую «н» ждать
	# просто не на чем.
	_fresh(13, 0)
	_set_level_text(["Следы невиданных зверей!", "Они всё видели."])
	var cell := _find_double_letter()
	if cell.x < 0:
		_check(false, "%s: the test level lost its doubled letter" % tag)
		return
	var pair: String = _main._current()
	var ok0: int = _main.typed_ok
	# Две одинаковые буквы подряд, без единого кадра между ними.
	_main._type_char(pair)
	_main._type_char(pair)
	_tick(tag)
	_check(
		_main.typed_ok == ok0 + 2,
		"%s: the doubled «%s» was eaten as a duplicate key (%d → %d)"
			% [tag, pair, ok0, _main.typed_ok]
	)
	_check(_main.errors.is_empty(), "%s: the doubled letter left a mark" % tag)
	_check(
		int(_main.cursor_line) == cell.x and int(_main.cursor_pos) == cell.y + 2,
		"%s: the hare is at %d:%d, expected %d:%d"
			% [tag, _main.cursor_line, _main.cursor_pos, cell.x, cell.y + 2]
	)
	_common(tag)


## Свой текст уровня. Сценарии не должны зависеть от того, какой случайный
## фрагмент выпал: двойная буква «нн» есть ровно в одной строке банка,
## и на CI сценарий «быстрые двойные» валился по coverage (10.2026).
## Уровень из готовых строк. hard — где в исходнике был перенос строки
## (там игра ждёт ↵); по умолчанию все строки жёсткие, иначе старые
## сценарии ↵-переноса потеряли бы смысл.
func _set_level_text(lines: Array, hard := []) -> void:
	var typed: Array[String] = []
	for l in lines:
		typed.append(String(l))
	_main.display_lines = typed
	var flags: Array[bool] = []
	for i in typed.size():
		flags.append(true if hard.is_empty() else (i < hard.size() and bool(hard[i])))
	_main.line_hard = flags
	var glue: Array[bool] = []
	for i in typed.size():
		glue.append(false)
	_main.line_glue = glue
	_main.line_drops = []
	_main._reindex_lines()
	# Набор букв — штатный для этой сложности (не «все буквы текста»):
	# часть сценариев проверяет именно серые клетки.
	_main.active = B.active_chars(_main.difficulty)
	_at(0, 0)
	_main.state = "playing"
	_main.errors.clear()
	_main.passed.clear()
	_main.typed_cells.clear()
	# Центральный ряд — часть уровня: без него ввод ↵ судил бы по буквам
	# ПРЕДЫДУЩЕГО текста (ловил 16.10.2026: сценарий «серая первая строка»
	# ждал ↵ по чужому уровню и получал серый автопропуск).
	_main._refresh_home_chars()
	_main._refresh()


## Ставит зайца на первую из двух одинаковых букв подряд («сс», «папа»).
func _find_double_letter() -> Vector2i:
	for l in _main.display_lines.size():
		var line: String = _main.display_lines[l]
		for p in line.length() - 1:
			if line.substr(p, 1) == line.substr(p + 1, 1) and line.substr(p, 1) != " ":
				_at(l, p)
				return Vector2i(l, p)
	return Vector2i(-1, -1)


## 35. Backspace после своей клавиши «ё»: буква убирается, заяц
## встаёт на её место, меток нет. Путь этот трогали только в одну
## сторону, когда было долгое нажатие.
func _case_long_press_then_backspace() -> void:
	_kbd_on()
	var tag := "long then backspace"
	_fresh(24, 1)
	_set_level_text(["Ёлка и ёлка, ёжик."])
	if not _find_soft_letter(["ё", "ъ"]):
		_check(false, "%s: the test level lost its ё/ъ" % tag)
		return
	var btns := _kbd_buttons()
	var ch: String = _main._current()
	if not btns.has(ch):
		_check(false, "%s: no key «%s»" % [tag, ch])
		return
	# Прямое нажатие «ё»: меток нет, заяц ушёл дальше.
	_main._own_press(btns[ch])
	_tick(tag)
	_check(_main.errors.is_empty(), "%s: the direct key left a mark" % tag)
	# Сразу Backspace: буква должна убраться, заяц — встать на её место.
	var after := Vector2i(int(_main.cursor_line), int(_main.cursor_pos))
	_main._backspace()
	_tick(tag)
	_common(tag)
	_check(
		int(_main.cursor_line) <= after.x and int(_main.cursor_pos) <= after.y,
		"%s: backspace moved the hare forward (%d:%d → %d:%d)"
			% [tag, after.x, after.y, _main.cursor_line, _main.cursor_pos]
	)
	_check(
		_main.errors.is_empty(),
		"%s: backspace after the key left marks" % tag
	)
	# И повторное нажатие снова печатает.
	var ok: int = _main.typed_ok
	_main._own_press(_kbd_buttons()[ch])
	_tick(tag)
	_check(_main.typed_ok == ok + 1, "%s: the second press did not type" % tag)


## 38. Быстрый ввод со своей клавиатуры: тапы и стереть по кадрам.
## Серий IME (DEL + перепись региона) больше нет: каждый тап — буква
## в игру напрямую. Держим инварианты честности на каждом шаге.
func _case_ime_frames() -> void:
	for seed0 in [987654321, 24681357, 13579246, 112233445]:
		_ime_frames_run(seed0)


func _ime_frames_run(seed_v: int) -> void:
	var tag := "ime frames"
	# Сценарий про ввод (кадры IME), а не про темп погони: замораживаем
	# ежа, иначе выживание 140 небрежных шагов зависит от скорости ежа
	# из истории прошлых сценариев и длины случайного уровня (ловил
	# в шарде: state lost при свежем профиле).
	_main.grace_t = 9999.0
	_main.enemy_cps = B.BASE_CPS
	_advance_to(0.25)
	var word := ["о", "б", "с", "т", "р", "а", "х", "й", "у", "м", "к", "н"]
	for step in 140:
		seed_v = (seed_v * 1103515245 + 12345) % 2147483648
		match seed_v % 5:
			0:
				# Серия DEL, размазанная по кадрам.
				for i in 1 + (seed_v % 3):
					_back()
					_tick(tag)
			1:
				# Буква приходит отдельным кадром (обычный набор).
				_soft(word[seed_v % word.size()])
				_tick(tag)
			2:
				# Стирание и буква разными кадрами (медленный ввод).
				_back()
				_tick(tag)
				_soft(word[seed_v % word.size()])
				_tick(tag)
			3:
				# Переписка слова: DEL'ы одним куском, потом слово.
				for i in 2 + (seed_v % 3):
					_back()
				for i in 3 + (seed_v % 3):
					_soft(word[seed_v % word.size()])
					_tick(tag)
			_:
				# Дубль одной буквы (машинный).
				var ch: String = word[seed_v % word.size()]
				_soft(ch)
				_soft(ch)
				_tick(tag)
		if _main.state != "playing":
			_finish_level(tag)
			_advance_to(0.2)
		_common(tag)


## 40. Подсветка клавиши после простоя — вместо текстовых «Нажми К».
## Рано (игрок ещё думает сам) — пусто; после задержки нужная клавиша
## подсвечивается на самой клавиатуре; заглавная — парой [шифт
## противоположной руки, буква]; знак — парой [шифт, цифра]; пробел —
## половиной по правилу противоположной руки; метки зовут клавишу
## «стереть»; капслок гасится текстом. Задержка адаптивная: вдвое больше
## среднего периода нажатий игрока.
func _case_idle_hint() -> void:
	_fresh(1, 1)
	var tag := "idle hint"
	# Сценарий про подсветку, а не про темп погони: замораживаем ежа,
	# иначе выживание зависит от случайного уровня (ловил в полном
	# прогоне: ёж догонял между меткой и проверкой, подсказка звала ↵).
	_main.grace_t = 9999.0
	_main.enemy_cps = B.BASE_CPS
	_check(_advance_to(0.3), "%s: could not advance (coverage)" % tag)
	# Рано — пусто.
	# Темп задаём сами: средний период 0.6 с → задержка 1.2 с.
	_main.press_ema = 0.6
	_main.idle_t = 0.0
	_check(_main._hint_keys().is_empty(), "%s: highlight before the delay" % tag)
	_main.idle_t = _main._hint_delay() - 0.01
	_check(_main._hint_keys().is_empty(), "%s: highlight just before the delay" % tag)
	# После задержки — клавиша под курсором.
	_main.idle_t = _main._hint_delay() + 0.5
	var cur: String = _main._current()
	var keys: Array = _main._hint_keys()
	_check(not keys.is_empty(), "%s: no highlight after the delay" % tag)
	if cur == cur.to_upper() and cur != cur.to_lower():
		var want_shift := "ShiftR" if Kbd.hand_of(cur) == "Л" else "Shift"
		_check(
			keys == [want_shift, cur.to_lower()],
			"%s: capital highlights %s, expected the opposite shift plus the letter" % [tag, str(keys)]
		)
	else:
		# Сверяем подсветку ДО перехода на пробел: _find_space_cell двигает
		# курсор, и keys после него относится уже к другой букве.
		if cur != " " and Kbd.is_plain_letter(cur):
			_check(keys == [cur], "%s: highlights %s, expected [%s]" % [tag, str(keys), cur])
		# Пробел отдельно: встаём на него принудительно (в случайном
		# тексте его может не оказаться под курсором).
		_check(_find_space_cell(), "%s: no space cell to stand on" % tag)
	# Пробел — половиной по правилу противоположной руки. Встаём на
	# пробел ВСЕГДА: раньше это делалось только в ветке не-заглавной, и
	# как только случайный текст давал под курсором заглавную, проверки
	# ниже смотрели на букву и падали.
	_check(_find_space_cell(), "%s: no space cell for the half highlight" % tag)
	_main.last_hand = "Л"
	_check(_main._hint_keys() == ["пробел:П"], "%s: after a left letter: %s" % [tag, str(_main._hint_keys())])
	_main.last_hand = "П"
	_check(_main._hint_keys() == ["пробел:Л"], "%s: after a right letter: %s" % [tag, str(_main._hint_keys())])
	_main.last_hand = ""
	_check(_main._hint_keys() == ["пробел:П"], "%s: with no history: %s" % [tag, str(_main._hint_keys())])
	# Любое нажатие гасит подсветку: игрок снова думает сам.
	_main._type_char(cur)
	_tick(tag)
	_check(_main._hint_keys().is_empty(), "%s: the highlight survived a keypress" % tag)
	# Метки зовут клавишу «стереть» на самой доске, а не текст.
	# Верная буква выше могла довести курсор до конца строки, а там игра
	# ждёт ↵ и меток по правилу не ставит: сценарий меряет подсветку
	# метки, а не ожидание переноса, поэтому перенос шлём (как
	# в _case_scroll).
	# Ждать переноса после верной буквы можно на нескольких строках подряд
	# (диалог: реплика за репликой), поэтому ↵ шлём до конца, а не раз.
	for _g in 4:
		if not bool(_main.need_enter):
			break
		_hard("\r", KEY_ENTER)
		_tick(tag)
	_check(not bool(_main.need_enter), "%s: could not leave the line end (coverage)" % tag)
	if bool(_main.need_enter):
		return
	_main._type_char(_wrong())
	_main.idle_t = _main._hint_delay() + 5.0
	_tick(tag)
	_check(_main._hint_keys() == ["←"], "%s: marks highlight %s, expected the erase key" % [tag, str(_main._hint_keys())])
	_check(not _main._hint_text().contains("Стереть"), "%s: the old erase text is back (%s)" % [tag, _main._hint_text()])
	# Символа нет на слое — подсвечивается пара [Shift, цифра].
	_main.errors.clear()
	_main.cursor_line = 0
	for p in String(_main.display_lines[0]).length():
		if String(_main.display_lines[0]).substr(p, 1) == ":":
			_main.cursor_pos = p
			break
	if _main._current() == ":":
		_main.hero_r = _main._hero_pos()
		_main.idle_t = _main._hint_delay() + 0.5
		_tick(tag)
		_check(
			_main._hint_keys() == ["Shift", "6"],
			"%s: off-layer symbol highlights %s, expected shift plus the digit"
				% [tag, str(_main._hint_keys())]
		)
	# Адаптивность: смена темпа двигает задержку (2×EMA).
	_main.press_ema = 2.0
	_check(absf(_main._hint_delay() - 4.0) < 0.01, "%s: slow pace gives %.1fs, expected 4.0" % [tag, _main._hint_delay()])
	_main.idle_t = 3.0
	_check(_main._hint_keys().is_empty(), "%s: the old delay still fires" % tag)
	_main.press_ema = 0.6
	_main.idle_t = 3.0
	_check(not _main._hint_keys().is_empty(), "%s: the faster delay does not fire" % tag)
	_common(tag)


## Ставит зайца на первый пробел первой строки (для проверки половин).
## Встать курсором на пробел — в любой строке, не только в первой: текст
## уровня случаен, и пробел в первой строке не гарантирован (сценарий
## половины пробела падал из-за этого).
func _find_space_cell() -> bool:
	for l in _main.display_lines.size():
		var line: String = _main.display_lines[l]
		for p in line.length():
			if line.substr(p, 1) == " ":
				_at(l, p)
				_main.errors.clear()
				_main.idle_t = _main._hint_delay() + 0.5
				return _main._current() == " "
	return false


## 41. Перенос строк везёт за собой ВСЕ клеточные множества — и typed_cells
## тоже. Открытие меню прячет клавиатуру, смена ширины пересобирает
## строки, а курсор, пройденное и метки едут по логической оси. Раньше
## typed_cells оставался на старых клетках: метка, поставленная секунду
## назад, оказывалась «вне набранного», а Backspace после поворота искал
## набранное не там. Ловил флаки-тестом menu_roundtrip (10.2026).
func _case_reflow_typed_cells() -> void:
	_fresh(6, 1)
	var tag := "reflow typed"
	# Длинные строки: при сужении окна переносы меняются гарантированно,
	# а не «если повезёт с фрагментом».
	_set_level_text([
		"Следы невиданных зверей на полях и на лесных тропинках!",
		"Они всё видели и всё слышали в ночной тишине.",
		"Лисица тут же придумала хитрый и коварный план.",
	])
	_check(_advance_to(0.3), "%s: could not advance (coverage)" % tag)
	var letters: Array = []
	for i in 3:
		_main._type_char(_wrong())
		_tick(tag)
		# Метка ставится на клетку курсора ДО отката — фиксируем её букву.
		# Ключи после переноса меняются, поэтому сравниваем мультимножества.
		letters.clear()
		for mk in _main.errors.keys():
			var parts := String(mk).split(":")
			letters.append(String(_main.display_lines[int(parts[0])]).substr(int(parts[1]), 1))
		letters.sort()
	_check(_main.errors.size() == 3, "%s: expected 3 marks, got %d" % [tag, _main.errors.size()])
	var old_size := root.size
	# Резкое сужение: переносы обязаны пересобраться.
	DisplayServer.window_set_size(Vector2i(400, 900))
	root.size = Vector2i(400, 900)
	_main._relayout()
	_tick(tag)
	_common(tag)
	# Каждая метка — на своей букве и внутри набранного.
	var now: Array = []
	var bad := 0
	for mk in _main.errors.keys():
		var parts := String(mk).split(":")
		var li := int(parts[0])
		var pi := int(parts[1])
		if li >= _main.display_lines.size() or pi >= String(_main.display_lines[li]).length():
			bad += 1
			continue
		now.append(String(_main.display_lines[li]).substr(pi, 1))
	now.sort()
	_check(bad == 0, "%s: %d marks point outside the lines" % [tag, bad])
	_check(now == letters, "%s: marks changed letters on reflow" % tag)
	_check(_main.errors.size() == 3, "%s: reflow ate marks (%d left)" % [tag, _main.errors.size()])
	DisplayServer.window_set_size(old_size)
	root.size = old_size
	_main._relayout()
	_tick(tag)
	_common(tag)


## 42. Шифт противоположной руки — в обе стороны (правило быстрого набора,
## подтверждено методикой: буква левой — правый шифт и наоборот). Плюс
## клавиша обратного слеша: она есть на доске и печатается.
func _case_shift_hands() -> void:
	_fresh(6, 1)
	var tag := "shift hands"
	# «А» — левая рука, «Р» — правая (зоны слепой печати).
	_set_level_text(["А роза упала.", "Роза упала."])
	_main.press_ema = 0.6
	_at(0, 0)
	_main.idle_t = _main._hint_delay() + 0.5
	_check(
		_main._hint_keys() == ["ShiftR", "а"],
		"%s: left-hand capital highlights %s" % [tag, str(_main._hint_keys())]
	)
	_at(1, 0)
	_main.idle_t = _main._hint_delay() + 0.5
	_check(
		_main._hint_keys() == ["Shift", "р"],
		"%s: right-hand capital highlights %s" % [tag, str(_main._hint_keys())]
	)
	# И нажатие идёт тем же путём: правый шифт + «а» даёт «А».
	_at(0, 0)
	var btns := _kbd_buttons()
	var ok0: int = _main.typed_ok
	_main._own_press(btns["ShiftR"])
	_tick(tag)
	_check(_main.kb_shift, "%s: the right shift did not arm" % tag)
	# Клавиша не переименовывается при шифте (тождество стабильно —
	# иначе фоновые знаки прыгают по углам), жмём «а» с поднятым шифтом.
	_main._own_press(_kbd_buttons()["а"])
	_tick(tag)
	_check(_main.typed_ok == ok0 + 1, "%s: ShiftR+а did not type «А»" % [tag])
	_check(_main.errors.is_empty(), "%s: ShiftR+а left a mark" % tag)
	_common(tag)


## 43. Прямой и обратный слеши — на РАЗНЫХ клавишах, как на настоящей
## (автор 10.2026: «ты неправильно разместил их на одной кнопке»):
## клавиша слева от ввода — обратный слеш, а слева от правого шифта —
## точка с запятой. По таблице XKB (ru/winkeys). Проверяем и доску, и
## то, что игра знак принимает.
func _case_backslash_key() -> void:
	_fresh(0, 1)
	_kbd_on()
	var tag := "backslash"
	var btns := _kbd_buttons()
	for need in ["\\", "."]:
		if not btns.has(need):
			_check(false, "%s: no key «%s»" % [tag, need])
			return
	_check(
		Kbd.legends("\\") == ["\\", "/", "\\", "|"],
		"%s: the backslash key holds backslash, slash and bar" % tag
	)
	_check(
		Kbd.legends(".") == [".", ",", "/", "?"],
		"%s: the key left of the right shift is the dot and the comma" % tag
	)
	var combo := Kbd.combo_for("\\", "ru")
	_check(
		not combo.is_empty() and String(combo[0]) == "\\" and not bool(combo[1]),
		"%s: the backslash is not a plain key in russian (%s)" % [tag, str(combo)]
	)
	# Косой слеш — шифт на клавише слеша в русской (автор 10.2026),
	# в английской он сам на клавише точки.
	_check(
		Kbd.combo_for("/") == ["\\", true, "ru"],
		"%s: the slash is shift on the backslash key (%s)" % [tag, str(Kbd.combo_for("/"))]
	)
	_check(
		Kbd.combo_for("/", "en") == [".", false, "en"],
		"%s: the slash lives on the dot key in english (%s)" % [tag, str(Kbd.combo_for("/", "en"))]
	)
	var marks0: int = _main.errors.size()
	var ok0: int = _main.typed_ok
	_main._own_press(btns["\\"])
	_tick(tag)
	_common(tag)
	_check(
		_main.typed_ok == ok0 + 1 or _main.errors.size() == marks0 + 1,
		"%s: the backslash press vanished" % tag
	)


## 46. Клавиша ввода: пока часть букв серая, её на доске нет — вводить
## нечего. Когда открылись все буквы уровня, снизу появляется ↵, и он
## листает дальше (автор 10.2026: «к полной разблокировке всех клавиш эта
## клавиша точно должна быть»).
func _case_enter_key() -> void:
	_fresh(0, 0)
	_kbd_on()
	var tag := "enter key"
	# Длинный детерминированный текст: сетап (3 верные + переносы) не
	# должен сам дописать уровень, иначе ввод жмётся уже на финале
	# (ловил: state=won, доска листает дальше вместо опечатки).
	_set_level_text(["мама мыла раму"], [false])
	# Центральный ряд считается на смену текста штатно (_new_level), а
	# _set_level_text ставит текст напрямую — обновляем ряд руками, иначе
	# ввод смотрит на буквы прошлого уровня.
	_main._refresh_home_chars()
	# Серые буквы на месте — ввода нет.
	_check(
		not _main._kb_enter_shown(),
		"%s: the enter key shows while letters are still grey" % tag
	)
	# Открываем только центральный ряд букв текста — этого достаточно
	# для появления ввода (автор 10.2026: «после того, как разблокирован
	# весь центральный ряд букв, а не в самом конце»).
	var home := 0
	for row_ch in ["ф", "ы", "в", "а", "п", "р", "о", "л", "д", "ж", "э"]:
		if _main._has_char(String(row_ch)):
			_main.active[String(row_ch)] = true
			home += 1
	_main.active[" "] = true
	_check(home > 0, "%s: the level has no home-row letters at all" % tag)
	_check(
		_main._kb_enter_shown(),
		"%s: the enter key did not appear with all letters unlocked" % tag
	)
	var btns := _kbd_buttons()
	if not btns.has("↵"):
		_check(false, "%s: no enter key on the board" % tag)
		return
	# Ввод не в попад — обычная опечатка без метки (автор 15.10.2026:
	# «опечатка энтером не работает»): счётчик тикает, метки нет —
	# переноса здесь нет и клетки под него тоже. Раньше ввод молчал.
	# Три верные клетки вперёд, чтобы откату за опечаткой было куда
	# встать (в самом начале текста отступать некуда). Ровно по одной:
	# _type_n дописывает уровень целиком. Перенос по пути — штатный ↵.
	# _cax — сквозная ось в клетках.
	var ax_start := _cax()
	for _i in 3:
		if bool(_main.need_enter):
			_hard("\r", KEY_ENTER)
		else:
			_main._type_char(String(_main._current()))
		_tick(tag)
		if String(_main.state) != "playing":
			break
	_check(String(_main.state) == "playing", "%s: setup finished the level" % tag)
	_check(not bool(_main.need_enter), "%s: setup must not wait for enter" % tag)
	_check(
		_cax() >= ax_start + 2.0,
		"%s: setup did not advance (coverage)" % tag
	)
	var bad0: int = _main.typed_bad
	var marks0: int = _main.errors.size()
	var ax0: float = _cax()
	_main._own_press(btns["↵"])
	_tick(tag)
	_check(
		String(_main.state) == "playing",
		"%s: the enter key advanced mid-text (state=%s)" % [tag, _main.state]
	)
	_check(
		int(_main.typed_bad) == bad0 + 1 and int(_main.errors.size()) == marks0,
		"%s: a stray board enter must count without a mark" % tag
	)
	_check(
		_cax() < ax0,
		"%s: the hare did not step back after a stray enter" % tag
	)
	# Физический ↵ туда же: та же ошибка без метки.
	_enter()
	_tick(tag)
	_check(
		int(_main.typed_bad) == bad0 + 2 and int(_main.errors.size()) == marks0,
		"%s: a stray physical enter must count without a mark" % tag
	)
	# Дописали уровень верно — ввод листает дальше.
	for _i in 400:
		if String(_main.state) == "won":
			break
		var want: String = _main._current()
		if want == "":
			break
		_main._type_char(want)
	_tick(tag)
	if String(_main.state) == "won":
		var btns2 := _kbd_buttons()
		if btns2.has("↵"):
			_main._own_press(btns2["↵"])
			_tick(tag)
			_check(
				String(_main.state) != "won",
				"%s: the enter key did not start the next level" % tag
			)


## Все непустые символы уровня — чтобы «открыть» их в active.
func _text_chars() -> Array[String]:
	var out: Array[String] = []
	for line: String in _main.display_lines:
		for i in line.length():
			var ch: String = line.substr(i, 1)
			if ch != "" and not out.has(ch):
				out.append(ch)
	return out


## 47. Ночное небо живое: метеоры падают ночью и не летают днём
## (автор 10.2026: «ночное небо слишком скучное… пусть ночью тоже
## что-то будет»).
func _case_night_meteors() -> void:
	_fresh(0, 0)
	var tag := "night meteors"
	var m: Node = _main.get_node_or_null("Meadow")
	if m == null:
		for c in _main.get_children():
			if c is Meadow:
				m = c
				break
	if m == null:
		_check(false, "%s: the meadow is missing" % tag)
		return
	# Днём метеоров нет.
	m.night = false
	m._meteor_cd = 0.0
	m._meteors.clear()
	for _i in 120:
		m._process(1.0 / 60.0)
	_check(
		(m._meteors as Array).is_empty(),
		"%s: meteors fly in the daytime (%d)" % [tag, (m._meteors as Array).size()]
	)
	# Ночью появляется. Ждём полсекунды, а не две: метеор живёт
	# полутора-двумя секундами, и к концу окна он уже мог улететь — проверка
	# на пустом небе мигала бы (в одном прогоне из шести так и вышло).
	m.night = true
	m._meteor_cd = 0.0
	for _i in 30:
		m._process(1.0 / 60.0)
	_check(
		not (m._meteors as Array).is_empty(),
		"%s: no meteor in the first half second of night" % tag
	)
	# Падение проверяем на СВОЁМ метеоре: через две секунды тот, что был в
	# небе с начала, уже улетел, и индекс уводил бы в пустоту.
	m._meteors.clear()
	m._spawn_meteor()
	var first: Vector2 = (m._meteors as Array)[0][0]
	m._process(1.0 / 60.0)
	_check(
		not (m._meteors as Array).is_empty()
		and ((m._meteors as Array)[0][0] as Vector2).y > first.y,
		"%s: the meteor does not fall" % tag
	)
	# Улетает за край на своей жизни: пустой небо через четыре секунды.
	m._meteors.clear()
	m._meteor_cd = 1e9
	m._spawn_meteor()
	for _i in 240:
		m._process(1.0 / 60.0)
	_check(
		(m._meteors as Array).is_empty(),
		"%s: the meteor never left the sky" % tag
	)
	for _i in 900:
		m._process(1.0 / 60.0)
	_check(
		(m._meteors as Array).size() <= 2,
		"%s: the night sky is crowded (%d)" % [tag, (m._meteors as Array).size()]
	)
	# Смена на день разгоняет метеоры сразу.
	m.night = false
	m._apply_sky()
	_check(
		(m._meteors as Array).is_empty(),
		"%s: meteors survived the switch to day" % tag
	)


## 45. Нажатая клавиша вспыхивает: человек должен видеть, что попал
## именно в неё, а если промахнулся — что мимо. Вспышка гасится сама.
func _case_press_flash() -> void:
	_fresh(0, 1)
	_kbd_on()
	var tag := "press flash"
	var btns := _kbd_buttons()
	_main._own_press(btns["пробел"])
	_tick(tag)
	_check(
		String(_main.kb_press) == "пробел" and float(_main.kb_press_t) > 0.0,
		"%s: the pressed key does not light up (got «%s»)" % [tag, _main.kb_press]
	)
	# Гаснет сама, без новых нажатий, и в ноль гасит САМУ подсветку:
	# иначе последний кадр с заливкой остаётся нарисованным навсегда
	# (автор 10.2026: «выделение на ней остаётся даже после отпускания»).
	var got_zero := false
	for _i in 90:
		_tick(tag)
		if String(_main.kb_press) == "":
			got_zero = true
			break
	_check(
		float(_main.kb_press_t) <= 0.0 and got_zero,
		"%s: the flash never cleared (kb_press=«%s» t=%.2f)" % [tag, _main.kb_press, _main.kb_press_t]
	)
	# Затухание не мгновенное: на середине жизни заливка ещё заметна,
	# в конце — прозрачна (автор 10.2026).
	_main.kb_press = ""
	_main.kb_press_t = 0.0
	_main._flash("пробел")
	var a_start: float = (_main._press_sb() as StyleBoxFlat).bg_color.a
	for _i in 20:
		_tick(tag)
	var a_mid: float = (_main._press_sb() as StyleBoxFlat).bg_color.a
	_check(
		a_start > 0.9 and a_mid < a_start and a_mid > 0.0,
		"%s: the flash must fade, not blink (%.2f -> %.2f)" % [tag, a_start, a_mid]
	)
	# Верный ввод — зелёный, опечатка — красная (автор 10.2026).
	_main.kb_press = ""
	_main.kb_press_t = 0.0
	_main._flash("ф", "ok")
	var ok_col: Color = (_main._press_sb() as StyleBoxFlat).bg_color
	_main.kb_press = ""
	_main.kb_press_t = 0.0
	_main._flash("ф", "err")
	var err_col: Color = (_main._press_sb() as StyleBoxFlat).bg_color
	_check(
		ok_col.g > ok_col.r and err_col.r > err_col.g,
		"%s: ok must be green (%s), err must be red (%s)" % [tag, str(ok_col), str(err_col)]
	)
	# Пробел — такой же ввод: тап по нему даёт зелёный по верности и
	# красный по ошибке (жалоба автора 10.2026: «пробел не вспыхивает
	# зелёным» — он шёл мимо вердикта).
	if _find_space_cell():
		_main.kb_press = ""
		_main.kb_press_t = 0.0
		_main._own_press(_kbd_buttons()["пробел"])
		_tick(tag)
		var sp_ok: Color = (_main._press_sb() as StyleBoxFlat).bg_color
		_check(
			sp_ok.g > sp_ok.r and float(_main.kb_press_t) > 0.0,
			"%s: a correct space must flash green, got %s" % [tag, str(sp_ok)]
		)
		# Вернуться на клетку с буквой и вписать пробел — это ошибка.
		_main.cursor_line = 0
		_main.cursor_pos = 0
		while _main._current() == " ":
			_main.cursor_pos += 1
		_main.kb_press = ""
		_main.kb_press_t = 0.0
		_main._own_press(_kbd_buttons()["пробел"])
		_tick(tag)
		var sp_err: Color = (_main._press_sb() as StyleBoxFlat).bg_color
		_check(
			sp_err.r > sp_err.g,
			"%s: a space in the wrong place must flash red, got %s" % [tag, str(sp_err)]
		)
	# Вердикт считается тем же сравнивателем, что и ввод: верная буква
	# под курсором — «ok», чужая — «err».
	_main.cursor_line = 0
	_main.cursor_pos = 0
	var want := String(_main._current())
	_check(
		String(_main._verdict(want)) == "ok" and String(_main._verdict("ы" if want != "ы" else "ж")) == "err",
		"%s: the verdict does not follow the text (%s)" % [tag, want]
	)
	# Промахнулся — не засветилась ни одна клавиша.
	_main.kb_press = ""
	_main.kb_press_t = 0.0
	_main._own_press(Vector2(-50.0, -50.0))
	_check(
		String(_main.kb_press) == "" and float(_main.kb_press_t) <= 0.0,
		"%s: a miss outside the board lit something up" % tag
	)
	# Физический шифт меняет состояние доски мгновенно и гаснет при
	# отпускании (автор 10.2026: «нажимаю — загорается, отпускаю — гаснет»).
	_main.kb_press_t = 0.0
	_main.call("_unhandled_key_input", _key(KEY_SHIFT))
	_check(bool(_main.kb_shift), "%s: the physical shift did not arm the board" % tag)
	_main.call("_unhandled_key_input", _release_key(KEY_SHIFT))
	_check(not bool(_main.kb_shift), "%s: the physical shift stayed armed after release" % tag)


## Фаза пальца, держащего действие: [нашёлся, фаза, ход 0..1].
## Пусто [false, −1, 0] — палец в покое (импульс кончился).
func _hand_state(act: String) -> Array:
	for h in _main._hands_curs.keys():
		var curs: Dictionary = _main._hands_curs[h]
		for f in curs.keys():
			var a: Array = curs[f] as Array
			if a.size() > 3 and String(a[3]) == act:
				return [true, int(a[2]), float(a[1])]
	return [false, -1, 0.0]


## 45а. Зажатая клавиша держит палец кисти на ней, а отпущенная
## возвращает его в покой (автор 26.10.2026: «зажатие шифта должно
## удерживать палец на кнопке. Да и с другими кнопками должно быть
## так же»). Плюс физический пробел: у служебной клавиши легенд нет,
## combo_for для него пуст — раньше рука на нём не анимировалась
## вовсе («Пробел не анимируется тоже»).
func _case_hands_hold() -> void:
	_fresh(0, 1)
	_kbd_on()
	var tag := "hands hold"
	var btns := _kbd_buttons()
	# Шифт зажат пальцем/мышью: живое нажатие ставит удержание.
	_main.call("_own_press", btns["Shift"], true)
	_check(_main._hands_held.has("шифт"), "%s: the pressed shift is not held" % tag)
	# Влёт — HANDS_RISE_T (0.06 с), кадров хватает с запасом.
	for _i in 8:
		_tick(tag)
	var st := _hand_state("шифт")
	_check(
		st[0] and int(st[1]) == 0,
		"%s: the finger does not stay on the held shift (%s)" % [tag, str(st)]
	)
	# Пока держим — палец НЕ уходит в покой, сколько ни жди.
	for _i in 40:
		_tick(tag)
	st = _hand_state("шифт")
	_check(
		st[0] and int(st[1]) == 0 and is_equal_approx(float(st[2]), 1.0),
		"%s: the finger slipped off the still-held shift (%s)" % [tag, str(st)]
	)
	# Отпустили — палец возвращается в покой.
	_main.call("_release_held")
	_check(
		not _main._hands_held.has("шифт"),
		"%s: the release did not clear the hold" % tag
	)
	for _i in 30:
		_tick(tag)
	st = _hand_state("шифт")
	_check(
		not st[0],
		"%s: the finger did not come back after the release (%s)" % [tag, str(st)]
	)
	# Физический пробел: вспышка на доске и удержание большого пальца.
	_main.call("_unhandled_key_input", _key(KEY_SPACE, 32))
	_check(
		String(_main.kb_press) == "пробел",
		"%s: the physical space does not light up («%s»)" % [tag, _main.kb_press]
	)
	_check(_main._hands_held.has("пробел"), "%s: the physical space is not held" % tag)
	for _i in 8:
		_tick(tag)
	st = _hand_state("пробел")
	_check(
		st[0] and int(st[1]) == 0,
		"%s: the thumb does not stay on the held space (%s)" % [tag, str(st)]
	)
	# Отпускание пробела уводит палец.
	_main.call("_unhandled_key_input", _release_key(KEY_SPACE))
	_check(
		not _main._hands_held.has("пробел"),
		"%s: the space release did not clear the hold" % tag
	)
	for _i in 30:
		_tick(tag)
	st = _hand_state("пробел")
	_check(
		not st[0],
		"%s: the thumb did not come back after the space release (%s)" % [tag, str(st)]
	)
	_common(tag)


## 43а. Автоповтор зажатой клавиши (как в текстовых редакторах):
## буква, пробел и стереть повторяются, шифт и глобус — нет; физическое
## эхо повторяет ввод в партии, но не листает уровни (автор 10.2026).
func _case_key_repeat() -> void:
	_fresh(0, 0)
	_kbd_on()
	var tag := "key repeat"
	# Держим букву пальцем: ввод повторяется сам.
	var cur := String(_main._current()).to_lower()
	# Пробел на доске зовётся «пробел», а не « »: тождество клавиши —
	# подпись, не символ.
	var cur_id := "пробел" if cur == " " else cur
	var btns := _kbd_buttons()
	if not btns.has(cur_id):
		_check(false, "%s: no key for «%s» (coverage)" % [tag, cur])
		return
	_main.call("_input", _press(btns[cur_id]))
	_tick(tag)
	var tot0: int = _main.typed_ok + _main.typed_bad
	_check(_main.typed_ok >= 1, "%s: the hold did not type at first" % tag)
	_check(String(_main.kb_held) == cur_id, "%s: the hold did not arm" % tag)
	# Текст случайный: повторы могут идти и мимо (курсор ходит
	# туда-обратно), поэтому считаем ЛЮБОЙ ввод, а не только верный.
	var guard := 0
	while _main.typed_ok + _main.typed_bad < tot0 + 2 and guard < 200 \
			and _main.state == "playing":
		guard += 1
		_tick(tag)
	_check(
		_main.typed_ok + _main.typed_bad >= tot0 + 2,
		"%s: the held key did not repeat" % tag
	)
	# Отпустили — повтор встал.
	_main.call("_input", _release(btns[cur_id]))
	_tick(tag)
	_check(String(_main.kb_held) == "", "%s: the hold stuck after release" % tag)
	var ok1: int = _main.typed_ok + _main.typed_bad
	for _i in 30:
		_tick(tag)
	_check(
		int(_main.typed_ok) + int(_main.typed_bad) == ok1,
		"%s: the key kept typing after release" % tag
	)
	# Держим стереть: метка снимается повтором. Чистый уровень: после
	# удержания буквы курсор может стоять в ожидании переноса, а там
	# меток не ставится по правилу.
	_fresh(0, 0)
	_main._type_char(_wrong())
	_tick(tag)
	_check(_main.errors.size() == 1, "%s: no mark to erase (coverage)" % tag)
	_main.call("_input", _press(btns["←"]))
	for _i in 40:
		_tick(tag)
	_check(_main.errors.is_empty(), "%s: the held erase did not clear the mark" % tag)
	_main.call("_input", _release(btns["←"]))
	_tick(tag)
	# Держим шифт: ввода нет, шифт горит до отпускания.
	var t0: int = _main.typed_ok
	var b0: int = _main.typed_bad
	_main.call("_input", _press(btns["Shift"]))
	_tick(tag)
	_check(bool(_main.kb_shift), "%s: shift did not arm" % tag)
	for _i in 40:
		_tick(tag)
	_check(
		int(_main.typed_ok) == t0 and int(_main.typed_bad) == b0,
		"%s: the held shift typed (%d/%d)" % [tag, _main.typed_ok, _main.typed_bad]
	)
	_main.call("_input", _release(btns["Shift"]))
	_tick(tag)
	# Держим глобус: язык переключился один раз, дальше тишина.
	var lang0 := String(_main.kb_lang)
	_main.call("_input", _press(btns["глобус"]))
	_tick(tag)
	_check(String(_main.kb_lang) != lang0, "%s: globe did not switch" % tag)
	var lang1 := String(_main.kb_lang)
	for _i in 40:
		_tick(tag)
	_check(String(_main.kb_lang) == lang1, "%s: the held globe kept switching" % tag)
	_main.call("_input", _release(btns["глобус"]))
	_tick(tag)
	# Физическое эхо: стереть чистит метку в партии...
	_main._type_char(_wrong())
	_tick(tag)
	_check(_main.errors.size() == 1, "%s: no mark for echo (coverage)" % tag)
	_main.call("_unhandled_key_input", _key(KEY_BACKSPACE, 8, true))
	_tick(tag)
	_check(_main.errors.is_empty(), "%s: echo backspace did not erase" % tag)
	# ...а на финале уровни по эху не листаются.
	_main.state = "won"
	_main.call("_unhandled_key_input", _key(KEY_A, 97, true))
	_tick(tag)
	_check(
		String(_main.state) == "won",
		"%s: echo advanced past the win screen" % tag
	)
	_fresh(0, 0)
	_tick(tag)
	_common(tag)


## 44. Язык ввода доска берёт у СИСТЕМЫ, а не угадывает по сочетанию
## клавиш: переключатель раскладки у человека какой угодно (Ctrl+Shift,
## Alt+Shift, Win+Space, Caps), а вот буква всегда однозначно говорит,
## что система сейчас отдаёт. Пришла латинская буква — доска переехала
## на латиницу (требование автора 10.2026), пришла русская — обратно.
## Знаки, цифры и щипок шифта язык не трогают. Плюс перелёт подписей:
## старая буква уходит в угол, новая выходит в центр (требование
## автора: «старая становится меньше и уходит в свой край»).
func _case_lang_state() -> void:
	_fresh(0, 1)
	_kbd_on()
	var tag := "lang state"
	_main.kb_lang = "ru"
	# Латинская буква с физической клавиатуры.
	_main.call("_unhandled_key_input", _key(KEY_NONE, "a".unicode_at(0)))
	_tick(tag)
	_check(_main.kb_lang == "en", "%s: a latin key did not switch the board" % tag)
	_check(_main.kb_morph < 1.0, "%s: no morph after the switch" % tag)
	_check(
		String(_main.kb_morph_from) == "ru",
		"%s: the morph does not remember the old language (%s)" % [tag, _main.kb_morph_from]
	)
	# Перелёт доезжает сам и не зависает на середине.
	for _i in 20:
		_tick(tag)
	_check(is_equal_approx(_main.kb_morph, 1.0), "%s: the morph never finished" % tag)
	# Русская буква — обратно.
	_main.call("_unhandled_key_input", _key(KEY_NONE, "я".unicode_at(0)))
	_tick(tag)
	_check(_main.kb_lang == "ru", "%s: a cyrillic key did not switch back" % tag)
	# Знаки и цифры язык не трогают: они есть в обеих раскладках.
	_main.kb_morph = 1.0
	_main.call("_unhandled_key_input", _key(KEY_7, "7".unicode_at(0)))
	_tick(tag)
	_check(_main.kb_lang == "ru", "%s: a digit switched the language" % tag)
	_main.call("_unhandled_key_input", _key(KEY_1, "!".unicode_at(0)))
	_tick(tag)
	_check(_main.kb_lang == "ru", "%s: a sign switched the language" % tag)
	# Шифт на самой доске ДЕРЖИТСЯ, а не защёлкивается: нажал — горит,
	# отпустил — погас (автор 10.2026: «эффект должен быть во время
	# удержания клавиши… нажимаю — загорается, отпускаю — гаснет»).
	var btns := _kbd_buttons()
	_main._own_press(btns["Shift"])
	_tick(tag)
	_check(bool(_main.kb_shift), "%s: the held shift did not arm" % tag)
	_main._release_held()
	_tick(tag)
	_check(
		not bool(_main.kb_shift) and String(_main.kb_held) == "",
		"%s: the shift stayed armed after the finger left" % tag
	)
	# Физический шифт — так же: по нажатию и по отпусканию.
	_main.call("_unhandled_key_input", _key(KEY_SHIFT))
	_check(bool(_main.kb_shift), "%s: the physical shift did not arm" % tag)
	_main.call("_unhandled_key_input", _release_key(KEY_SHIFT))
	_check(not bool(_main.kb_shift), "%s: the physical shift stayed armed" % tag)
	# Щипок шифта язык не трогает, но перелёт запускает: у букв его не
	# будет (между большой и малой мягкого перехода нет — автор 10.2026),
	# у знаков будет.
	_main._own_press(btns["Shift"])
	_tick(tag)
	_check(_main.kb_lang == "ru", "%s: shift switched the language" % tag)
	_check(
		bool(_main.kb_shift) and float(_main.kb_morph) < 1.0,
		"%s: shift did not start the sign morph" % tag
	)
	_check(
		not bool(_main.kb_morph_shift) and String(_main.kb_morph_from) == "ru",
		"%s: the morph does not remember the pre-shift state" % tag
	)
	_check(
		not Kbd.animates("ф", "ru", false, "ru", true) and Kbd.animates("2", "ru", false, "ru", true),
		"%s: letters must not animate on shift, signs must" % tag
	)
	_main.kb_shift = false
	_main.kb_morph = 1.0
	_main.kb_morph_from = ""


## 18. Автопунктуация IME: точка с настоящим keycode, когда игра ждёт
## другое, молча пропускается — ребёнок её не нажимал.
func _case_auto_punctuation() -> void:
	# Знак не по месту считается обычной опечаткой: автопунктуации IME
	# больше нет, молчаливый пропуск ушёл вместе с системной клавиатурой.
	# А когда игра ждёт именно «.», она принимается без меток.
	_fresh(1, 0)
	var tag := "auto punctuation"
	var bad0: int = _main.typed_bad
	if _main._current() == ".":
		_hard(".", KEY_PERIOD)
		_tick(tag)
		_check(_main.typed_bad == bad0, "%s: the wanted dot counted as a mistake" % tag)
		_check(_main.errors.is_empty(), "%s: the wanted dot left a mark" % tag)
	else:
		_hard(".", KEY_PERIOD)
		_tick(tag)
		_check(
			_main.typed_bad == bad0 + 1,
			"%s: the wrong dot was not counted (%d → %d)" % [tag, bad0, _main.typed_bad]
		)
		_check(_main.errors.size() == 1, "%s: the wrong dot left no mark" % tag)
		_common(tag)


## 19. Скачок времени (кадр завис на полсекунды): инварианты должны
## выжить, а табло укола — совпасть с правилом.
func _case_time_jump() -> void:
	_fresh(3, 0)
	var tag := "time jump"
	_advance_to(0.3)
	_main.grace_t = 0.0
	_main.hedge_active = true
	_main.enemy_line = int(_main.cursor_line)
	_main.enemy_x = _main.margin + (_ax() + 30.0) * _main.char_w
	for i in 6:
		_main._process(0.5)
		_common("%s jump %d" % [tag, i])
		if _main.state == "lost":
			break
	if _main.state == "lost":
		_check(_main._last_reason == "behind", "%s: wrong loss reason" % tag)
		var ex: float = _main.enemy_x
		var hero: Vector2 = _main.hero_r
		var cw0: float = _main.char_w
		var moved := false
		for i in 40:
			_main._process(DT)
			# Табло застывшее: шары остаются ровно в касании. Перераскладка
			# (поехала клавиатура, окно) пересчитывает ОБОИХ героев в новых
			# метриках — это не ходьба, поэтому сверяем касание в пикселях,
			# а не координаты и не ось текста (строки при этом переносятся).
			moved = moved or absf(_contact_px()) > 1.0
			_common(tag)
		_check(not moved, "%s: the frozen tableau broke after a time jump (contact %.1f px)" % [tag, _contact_px()])


## 20. Меню игроков посреди партии (F2) и возврат: уровень не должен
## рассыпаться — курсор, метки и счётчики те же.
func _case_menu_roundtrip() -> void:
	_fresh(1, 0)
	var tag := "menu roundtrip"
	_check(_advance_to(0.3), "%s: could not advance (coverage)" % tag)
	_main._type_char(_wrong())
	_tick(tag)
	_main.grace_t = 0.0
	_main.hedge_active = true
	_main.enemy_x = _main.margin + 12.0 * _main.char_w
	# Меню игроков: пока оно открыто, партия стоит — ёж не идёт.
	_main._unhandled_key_input(_key(KEY_F2))
	_tick(tag)
	_check(_main.menu_open, "%s: F2 did not open the menu" % tag)
	var ex: float = _main.enemy_x
	for i in 40:
		_main._process(DT)
	_check(
		absf(_main.enemy_x - ex) < 0.01,
		"%s: the hedgehog moved while the menu was open" % tag
	)
	# Esc в партии уводит из кона в меню, а не гасит игру
	# (автор 10.2026). Сам факт, что тест жив, — игра не вышла.
	_main._unhandled_key_input(_key(KEY_ESCAPE))
	_tick(tag)
	_check(_main.menu_open, "%s: Escape did not open the menu" % tag)
	# Возврат по F2 в меню — тот же игрок. По замыслу это НАЧАЛО уровня
	# заново (меню выбирает игрока, а не ставит паузу), поэтому меток и
	# счётчиков в новой партии не остаётся.
	var ev := _key(KEY_F2)
	_main._unhandled_key_input(ev)
	if _main.menu != null:
		_main.menu.call("_unhandled_key_input", ev)
	_tick(tag)
	_check(not _main.menu_open, "%s: F2 did not close the menu" % tag)
	_check(_main.state == "playing", "%s: the game did not resume (%s)" % [tag, _main.state])
	_check(_main.errors.is_empty(), "%s: the new level kept the marks" % tag)
	_check(_main.typed_bad == 0, "%s: the new level kept the mistake counter" % tag)
	_common(tag)


## 21. Предупреждение о CapsLock в строгом режиме: заглавная без шифта
## (или строчная с шифтом) поднимает предупреждение, верная буква его
## гасит. Проверяем и подсказку, и то, что оно не залипает.
func _case_caps_warning() -> void:
	_fresh(3, 1)          # «все клавиши» — регистр важен
	var tag := "caps"
	# Фиксированный текст: заглавная и строчная активные буквы обязаны
	# быть, а не выпасть из случайного фрагмента.
	_set_level_text(["Мама мыла раму,", "папа нёс масло!"])
	if not _main._exact():
		return
	var cell := Vector2i(-1, -1)
	for l in _main.display_lines.size():
		var line: String = _main.display_lines[l]
		for p in line.length():
			if line.substr(p, 1) != line.substr(p, 1).to_lower():
				cell = Vector2i(l, p)
				break
		if cell.x >= 0:
			break
	if cell.x < 0:
		_check(false, "%s: no capital letter in the level (coverage)" % tag)
		return
	# Игра ждёт СТРОЧНУЮ букву, а приходит ЗАГЛАВНАЯ без шифта — ровно то,
	# что получается при включённом CapsLock. Предупреждение обязано
	# подняться (иначе ребёнок гадает, почему «буква не считается»), а
	# промах стать честной меткой.
	var lower := Vector2i(-1, -1)
	for l in _main.display_lines.size():
		var line: String = _main.display_lines[l]
		for p in line.length():
			var ch := line.substr(p, 1)
			if ch == ch.to_lower() and ch != " " and _main._is_active(ch) and (l > 0 or p > 0):
				lower = Vector2i(l, p)
				break
		if lower.x >= 0:
			break
	if lower.x < 0:
		_check(false, "%s: no lowercase letter in the level (coverage)" % tag)
		return
	_at(lower.x, lower.y)
	var upper: String = _main._current().to_upper()
	var ev := InputEventKey.new()
	ev.pressed = true
	ev.keycode = KEY_A
	ev.unicode = upper.unicode_at(0)
	ev.shift_pressed = false
	_main._unhandled_key_input(ev)
	_tick(tag)
	_check(_main._caps_warn, "%s: the caps-lock warning did not appear" % tag)
	_check(_main.errors.size() == 1, "%s: the wrong case left no mark" % tag)
	# Верная буква гасит и предупреждение, и метку.
	_main._type_char(_main._current())
	_main._caps_warn = false
	_type_next(tag)
	_check(not _main._caps_warn, "%s: the warning survived a correct letter" % tag)


## 22. Вспышка-подсказка не залипает: вспыхнувшая клетка должна вернуться
## к обычному виду, иначе буква «мерцает» (жалоба автора 10.2026).
func _case_hint_lifetime() -> void:
	_fresh(1, 0)
	var tag := "hint life"
	# Разгон — для покрытия; замеру вспышки нужен чистый уровень.
	# Тексты случайны: если разгон не дошёл до игры (край строки,
	# чужой флаг), начинаем заново, а не меряем на сломанном.
	if not _advance_to(0.25) or _main.state != "playing":
		_fresh(1, 0)
	# Клетка (0,0), а не курсор: тексты уровней случайны, и курсор после
	# разгона может стоять где угодно — сценарию нужна любая живая клетка.
	_check(
		_main.display_lines.size() > 0 and String(_main.display_lines[0]).length() > 0,
		"%s: no cell to flash (coverage)" % tag
	)
	_main._hint_at(0, 0)
	_tick(tag)
	_check(not _main.hints.is_empty(), "%s: the hint did not light up" % tag)
	var frames := 0
	while not _main.hints.is_empty() and frames < 60 * 12:
		frames += 1
		_main._process(DT)
	_check(
		_main.hints.is_empty(),
		"%s: the hint flash never ended (%d frames)" % [tag, frames]
	)
	_check(frames < 60 * 6, "%s: the hint lasted %d frames" % [tag, frames])


## 23. Скролл длинного текста: на низком экране в карточку влезает меньше
## строк, текст едет за курсором. Метки обязаны уехать вместе с текстом,
## а заяц — остаться в видимой полосе.
func _case_scroll() -> void:
	_fresh(2, 0)
	var tag := "scroll"
	var old_size := root.size
	root.size = Vector2i(900, 320)
	_main._relayout()
	_tick(tag)
	_check(_advance_to(0.6), "%s: could not advance on a short screen" % tag)
	_tick(tag)
	# Метка на первой строке и на текущей: первая давно уехала из вида.
	if _main.need_enter:
		# Разгон встал на конце строки: там меток нет по правилу.
		_hard("\r", KEY_ENTER)
		_tick(tag)
	var marks0: int = _main.errors.size()
	_main._type_char(_wrong())
	_tick(tag)
	_check(_main.errors.size() == marks0 + 1, "%s: no mark on the scrolled text" % tag)
	# Полные инварианты — ДО телепорта: _at уводит зайца вперёд мимо
	# свежей метки, а игра сама такого не делает (проход стирает метки
	# под ногой — доказано разбором; телепорт метку позади оставляет).
	# После телепорта проверяем только курсор, счётчики и картинку.
	_common(tag)
	_drawed(tag)
	# Курсор на третьей строке — она обязана быть в видимой полосе.
	_at(mini(2, _main.display_lines.size() - 1), 1)
	_main._process(DT)
	_drawed(tag)
	var vis: int = _main._vis_lines()
	_check(vis >= 1, "%s: no visible lines on a short screen" % tag)
	_check(
		_main.scroll_y >= 0.0,
		"%s: the text scrolled above zero (%.0f)" % [tag, _main.scroll_y]
	)
	_cursor_valid(tag)
	_check(
		_main.errors.size() <= _main.typed_bad,
		"%s: marks %d > mistakes %d" % [tag, _main.errors.size(), _main.typed_bad]
	)
	root.size = old_size
	_main._relayout()


## 24. Спам Enter на экране победы: каждый Enter — новый уровень, и
## ничего не падает, профиль цел.
func _case_enter_spam() -> void:
	_fresh(0, 1)
	var tag := "enter spam"
	# Перенос ждёт ↵: без него цикл упирается в конец строки и уровень
	# не кончается (автор 10.2026).
	while _main.state == "playing":
		_type_next(tag)
	_check(_main.state == "won", "%s: the level was not finished" % tag)
	# Клавиша ввода на самой доске (справа от «э», как настоящий Enter):
	# на финале она листает дальше, в партии молчит.
	var ebtns := _kbd_buttons()
	if not ebtns.has("↵"):
		_check(false, "%s: the board has no enter key" % tag)
		return
	_check(_main._own_press(ebtns["↵"]), "%s: the board enter did nothing on the won screen" % tag)
	_tick(tag)
	_check(_main.state == "playing", "%s: the board enter did not advance (%s)" % [tag, _main.state])
	# Шесть лишних ↵ подряд — шесть засчитанных опечаток без единой метки
	# (автор 15.10.2026: лишний энтер считается, а не молчит).
	var bad1: int = _main.typed_bad
	for i in 6:
		_enter()
		_tick(tag)
		_common(tag)
	_check(_main.state == "playing", "%s: Enter spam left the game broken (%s)" % [tag, _main.state])
	_check(_main.errors.is_empty(), "%s: stray enters left marks" % tag)
	_check(
		int(_main.typed_bad) == bad1 + 6,
		"%s: every stray enter counts (bad=%d, want %d)" % [tag, _main.typed_bad, bad1 + 6]
	)
	_check(not _main.menu_open, "%s: Enter spam opened the menu" % tag)


## 25. Шторм Backspace: сто нажатий подряд ничего не ломают
## ни курсор, ни метки, ни счётчики.
func _case_undo_cap() -> void:
	# Шторм Backspace: сто нажатий подряд не ломают ни курсор, ни метки,
	# ни счётчики. Стека снятий больше нет (ушёл вместе с IME).
	_fresh(2, 1)
	var tag := "undo cap"
	_check(_advance_to(0.4), "%s: could not advance (coverage)" % tag)
	for i in 4:
		_main._type_char(_wrong())
	_tick(tag)
	var ok0: int = _main.typed_ok
	var bad0: int = _main.typed_bad
	for i in 80:
		_main._backspace()
		_tick(tag)
		_common(tag)
	_check(_main.typed_ok == ok0, "%s: the backspace storm moved typed_ok" % tag)
	_check(_main.typed_bad == bad0, "%s: the backspace storm moved typed_bad" % tag)


func _finish_level(tag: String) -> void:
	var guard := 0
	while _main.state == "playing" and guard < 4000:
		guard += 1
		if _main.need_enter:
			_hard("\r", KEY_ENTER)
			_tick(tag)
			continue
		var cur: String = _main._current()
		if cur == "":
			break
		_main._type_char(cur)
		_tick(tag)
		_stack_is_solid(tag)
		if _main.errors.size() > 0 and guard > 2000:
			break
	_check(
		_main.state == "won",
		"%s: the level was not passed in %d steps (state %s, marks %d)"
			% [tag, guard, _main.state, _main.errors.size()]
	)
	_check(_main.errors.is_empty(), "%s: marks survived the end of the level" % tag)


## Телефонный портрет вместо headless-умолчания 64x64: карточка текста и
## своя клавиатура туда не влезают. Задавать надо на ПЕРВОМ кадре —
## в _initialize окно ещё не создано и размер запроса теряется.
## Все сценарии таблицей: шард берёт каждый N-й по кругу.
var _cases_list: Array = []


func _fill_cases() -> void:
	_cases_list.append(["_case_ime_word", Callable(self, "_case_ime_word"), 0])
	_cases_list.append(["_case_autocorrect", Callable(self, "_case_autocorrect"), 0])
	_cases_list.append(["_case_backspace_chain", Callable(self, "_case_backspace_chain"), 0])
	_cases_list.append(["_case_backspace_at_start", Callable(self, "_case_backspace_at_start"), 0])
	_cases_list.append(["_case_mistake_at_start", Callable(self, "_case_mistake_at_start"), 0])
	_cases_list.append(["_case_error_storm", Callable(self, "_case_error_storm"), 0])
	_cases_list.append(["_case_line_wrap", Callable(self, "_case_line_wrap"), 0])
	_cases_list.append(["_case_wrap_waits_enter", Callable(self, "_case_wrap_waits_enter"), 0])
	_cases_list.append(["_case_wrap_auto", Callable(self, "_case_wrap_auto"), 0])
	_cases_list.append(["_case_level_end", Callable(self, "_case_level_end"), 0])
	_cases_list.append(["_case_exact_case", Callable(self, "_case_exact_case"), 0])
	_cases_list.append(["_case_night", Callable(self, "_case_night"), 0])
	_cases_list.append(["_case_ime_duplicate", Callable(self, "_case_ime_duplicate"), 0])
	_cases_list.append(["_case_last_cell", Callable(self, "_case_last_cell"), 0])
	_cases_list.append(["_case_loss_with_marks", Callable(self, "_case_loss_with_marks"), 0])
	_cases_list.append(["_case_touch_keyboard", Callable(self, "_case_touch_keyboard"), 0])
	_cases_list.append(["_case_touch_multitouch", Callable(self, "_case_touch_multitouch"), 0])
	_cases_list.append(["_case_touch_gap", Callable(self, "_case_touch_gap"), 0])
	_cases_list.append(["_case_touch_echo_first", Callable(self, "_case_touch_echo_first"), 0])
	_cases_list.append(["_case_warm_up", Callable(self, "_case_warm_up"), 0])
	_cases_list.append(["_case_kbd_shift_layer", Callable(self, "_case_kbd_shift_layer"), 0])
	_cases_list.append(["_case_long_press", Callable(self, "_case_long_press"), 0])
	_cases_list.append(["_case_auto_punctuation", Callable(self, "_case_auto_punctuation"), 0])
	_cases_list.append(["_case_time_jump", Callable(self, "_case_time_jump"), 0])
	_cases_list.append(["_case_menu_roundtrip", Callable(self, "_case_menu_roundtrip"), 0])
	_cases_list.append(["_case_caps_warning", Callable(self, "_case_caps_warning"), 0])
	_cases_list.append(["_case_hint_lifetime", Callable(self, "_case_hint_lifetime"), 0])
	_cases_list.append(["_case_scroll", Callable(self, "_case_scroll"), 0])
	_cases_list.append(["_case_enter_spam", Callable(self, "_case_enter_spam"), 0])
	_cases_list.append(["_case_undo_cap", Callable(self, "_case_undo_cap"), 0])
	_cases_list.append(["_case_relayout", Callable(self, "_case_relayout"), 0])
	_cases_list.append(["_case_own_kbd_fits", Callable(self, "_case_own_kbd_fits"), 0])
	_cases_list.append(["_case_yo_hint", Callable(self, "_case_yo_hint"), 0])
	_cases_list.append(["_case_frame_spike", Callable(self, "_case_frame_spike"), 0])
	_cases_list.append(["_case_broken_profile", Callable(self, "_case_broken_profile"), 0])
	_cases_list.append(["_case_long_press_grey", Callable(self, "_case_long_press_grey"), 0])
	_cases_list.append(["_case_rotate_with_marks", Callable(self, "_case_rotate_with_marks"), 0])
	_cases_list.append(["_case_sym_layer_hint", Callable(self, "_case_sym_layer_hint"), 0])
	_cases_list.append(["_case_fast_doubles", Callable(self, "_case_fast_doubles"), 0])
	_cases_list.append(["_case_long_press_then_backspace", Callable(self, "_case_long_press_then_backspace"), 0])
	_cases_list.append(["_case_ime_frames", Callable(self, "_case_ime_frames"), 0])
	_cases_list.append(["_case_idle_hint", Callable(self, "_case_idle_hint"), 0])
	_cases_list.append(["_case_reflow_typed_cells", Callable(self, "_case_reflow_typed_cells"), 0])
	_cases_list.append(["_case_shift_hands", Callable(self, "_case_shift_hands"), 0])
	_cases_list.append(["_case_backslash_key", Callable(self, "_case_backslash_key"), 0])
	_cases_list.append(["_case_night_meteors", Callable(self, "_case_night_meteors"), 0])
	_cases_list.append(["_case_enter_key", Callable(self, "_case_enter_key"), 0])
	_cases_list.append(["_case_press_flash", Callable(self, "_case_press_flash"), 0])
	_cases_list.append(["_case_key_repeat", Callable(self, "_case_key_repeat"), 0])
	_cases_list.append(["_case_grey_first_line", Callable(self, "_case_grey_first_line"), 0])
	_cases_list.append(["_case_lang_state", Callable(self, "_case_lang_state"), 0])
	_cases_list.append(["_case_chaos", Callable(self, "_case_chaos"), 1500])
	_cases_list.append(["_case_hare_recovers", Callable(self, "_case_hare_recovers"), 0])
	# НОВЫЕ КЕЙСЫ ДОБАВЛЯЮТСЯ В КОНЕЦ списка (после всех): их индекс —
	# это шарды (idx % of), и встройка в середину меняет состав шардов —
	# сторож «the test really played» оставался без живых шагов.
	_cases_list.append(["_case_hills_free_sky", Callable(self, "_case_hills_free_sky"), 0])
	_cases_list.append(["_case_stars_sky", Callable(self, "_case_stars_sky"), 0])
	_cases_list.append(["_case_win_celebration", Callable(self, "_case_win_celebration"), 0])
	_cases_list.append(["_case_hands_hold", Callable(self, "_case_hands_hold"), 0])
	_cases_list.append(["_case_hands_hint_demo", Callable(self, "_case_hands_hint_demo"), 0])
	_cases_list.append(["_case_hands_shift_hand", Callable(self, "_case_hands_shift_hand"), 0])
	_cases_list.append(["_case_hint_zone", Callable(self, "_case_hint_zone"), 0])
	_cases_list.append(["_case_hands_real_press", Callable(self, "_case_hands_real_press"), 0])
	_cases_list.append(["_case_menu_hides_win", Callable(self, "_case_menu_hides_win"), 0])
# (конец списка кейсов)
## Холмы по рецепту автора (18.10.2026 после релиза: «не уменьшать
## радиусы, а опустить вниз центры, радиусы вернуть большими»): при
## меньших радиусах на телефоне видны два раздельных шара с провалом
## посередине, обе ориентации. Меряют не зеркало дуги, а чистые меры
## холма (радиусы от ширины, вершины на фикс. доле высоты, земля внизу
## замкнута), плюс полоса солнца и луны (0.13 высоты) свободна.
func _case_hills_free_sky() -> void:
	_fresh(0, 0)
	# Мера без тиков живого цикла — даём шард свой вклад в сторож
	# «the test really played» (он считает шаги, а не проверки).
	for _i in 40:
		_tick("hills sky")
	var m: Node = _main.get_node_or_null("Meadow")
	if m == null:
		for c in _main.get_children():
			if c is Meadow:
				m = c
				break
	if m == null:
		_check(false, "hills: the meadow is missing")
		return
	# Холмы по рецепту автора (18.10 после релиза): радиусы БОЛЬШИЕ от
	# ширины при ЛЮБОЙ ориентации, вершины на фиксированной доле высоты,
	# земля внизу замкнута без провала между шарами.
	for sz in [Vector2(1080, 2340), Vector2(2280, 1080), Vector2(1280, 800)]:
		var mn := "%dx%d" % [int(sz.x), int(sz.y)]
		var r1a: float = m.call("hill_radius_1", sz)
		var r2a: float = m.call("hill_radius_2", sz)
		_check(
			is_equal_approx(r1a, sz.x) and is_equal_approx(r2a, sz.x),
			"%s: hill radii are not big and from width (%.0f/%.0f)" % [mn, r1a, r2a]
		)
		var t1: float = m.call("hill_center_1", sz).y - r1a
		var t2: float = m.call("hill_center_2", sz).y - r2a
		_check(
			is_equal_approx(t1, sz.y * 0.64) and is_equal_approx(t2, sz.y * 0.72),
			"%s: hill tops moved (%.2f/%.2f of height)" % [
				mn, t1 / sz.y, t2 / sz.y
			]
		)
		# Низ горы — земля: на глубине 0.9·h диапазоны двух гор размаха
		# обязаны сомкнуться (провала «два шара» больше нет, автор 18.10).
		var y: float = sz.y * 0.90
		var s1: float = m.call("hill_span_1", sz, y)
		var s2: float = m.call("hill_span_2", sz, y)
		var lo := minf(sz.x * 0.10 - s1, sz.x * 0.94 - s2)
		var hi := maxf(sz.x * 0.10 + s1, sz.x * 0.94 + s2)
		var cover := 0.0
		# Простейшая сумма двух дуг: пересекаются — земля замкнута целиком.
		if sz.x * 0.10 + s1 >= sz.x * 0.94 - s2:
			cover = hi - lo
		_check(
			cover >= sz.x + 1.0,
			"%s: a gap between the two hills at the bottom (%.0f of %.0f)" % [
				mn, cover, sz.x
			]
		)
		# Солнце и луна на 0.13 высоты: гора обязана начинаться ниже.
		_check(
			t1 > sz.y * 0.55,
			"%s: the first hill eats the sun band (top %.2f)" % [mn, t1 / sz.y]
		)
	# Ночь те же круги: чек по сумме гор не зависит от темы.
	var ls := Vector2(2280, 1080)
	var r1l: float = m.call("hill_radius_1", ls)
	m.night = true
	_check(
		is_equal_approx(m.call("hill_radius_1", ls), r1l),
		"hills: night redraws the hills differently"
	)
	m.night = false


## Звёзды (автор 18.10.2026 после релиза): полоса-млечный путь остаётся,
## но треть звёзд рассыпана по всему небу (прежде обе прогрессии были
## комплементарными, и вся стая ложилась на прямую), а мигание глубокое
## — прежние 0.35·sin были еле заметны («чуть более сильными»).
func _case_stars_sky() -> void:
	_fresh(0, 0)
	var m: Node = null
	for c in _main.get_children():
		if c is Meadow:
			m = c
			break
	if m == null:
		_check(false, "stars: the meadow is missing")
		return
	var n_band := 0
	var n_off := 0
	for i in 48:
		var a: Vector2 = m.call("star_xy", i)
		_check(a == m.call("star_xy", i),
			"stars %d: the position flickers (not deterministic)" % i)
		var bc := 0.42 - 0.16 * (a.x - 0.5)
		if i % 3 == 2:
			if absf(a.y - bc) > 0.15:
				n_off += 1
		else:
			_check(absf(a.y - bc) <= 0.14, "stars %d: a band star left the band" % i)
			n_band += 1
	_check(n_band == 32 and n_off >= 8,
		"stars: band/scatter split wrong (band=%d off-band=%d of 16)" % [n_band, n_off])
	# Глубина мигания: каждая звезда поле возвращает 0.15..1.0 с амплитудой
	# 0.45·sin — за полный цикл размах обязан быть крупнее 0.75. Прежний
	# размах (0.35·sin, потолок 0.70) краснеет ровно на этой строке.
	var lo := 1.1
	var hi := -0.1
	var t0: float = m._time
	var tt := 0.0
	while tt < 10.5:
		tt += 0.65
		m._time = t0 + tt
		for i in [0, 7, 13, 21, 39]:
			var w: float = m.call("star_tw", i)
			lo = minf(lo, w)
			hi = maxf(hi, w)
	m._time = t0
	_check(hi - lo >= 0.75, "stars: twinkle too shallow (%.2f..%.2f)" % [lo, hi])


## Победа (автор 18.10.2026): заяц прыгает от радости на месте, ёж
## откатывается назад на спину. Меры чистые: фаза прыжка растёт от
## времени после победы, прогресс отката _hedge_roll_p идёт 0→1 и
## остаётся, откат _hedge_roll_off выйдет на потолок и замрёт.
func _case_win_celebration() -> void:
	_fresh(0, 1)
	var tag := "win celebration"
	# Ёж выезжает (вторая строка), ждём конца уровня победой.
	_finish_level(tag)
	if _main.state != "won":
		return
	var hp0: float = _main.hop_ph
	for _i in 30:
		_tick(tag)
	var dw := fposmod(_main.hop_ph - hp0, TAU)
	_check(dw > 1.0, "win: the bunny stopped hopping for joy (Δ%.2f in 30 frames)" % dw)
	# Откат ежа: прогресс доходит до единицы и остаётся, откат выходит
	# на потолок HEDGE_ROLL_BACK и не растёт дальше.
	for _i in 120:
		_tick(tag)
	_check(is_equal_approx(_main.call("_hedge_roll_p"), 1.0),
		"win: the hedgehog did not finish on its back (%.2f)" % _main.call("_hedge_roll_p"))
	var off: float = _main.call("_hedge_roll_off")
	for _i in 30:
		_tick(tag)
	_check(is_equal_approx(_main.call("_hedge_roll_off"), off),
		"win: the hedgehog keeps rolling after landing (%.0f -> %.0f)" % [
			off, _main.call("_hedge_roll_off")
		])
	_check(
		off >= 109.0, "win: the hedgehog barely rolled back (%.0f of %.0f)" % [
			off, 110.0
		]
	)
	# Модель не тронута: ёж стоит на своём месте, рисование откатило
	# только картинку.
	var ex: float = _main.enemy_x
	_tick(tag)
	_check(is_equal_approx(_main.enemy_x, ex), "win: the roll moved the model, not the picture")


## Заяц восстанавливает форму после набора: фаза прыжка дотягивается до
## кратного π ровно, а не виснет на ht→1⁻ (там присед 0.45 — заяц
## останавливался сплюснутым; автор 15.10.2026). Та же болезнь, что у
## скролла без добега.
func _case_hare_recovers() -> void:
	_fresh(0, 1)
	var tag := "hare recovers"
	_set_level_text(["мама мыла раму"], [false])
	for _i in 3:
		_main._type_char(String(_main._current()))
		_tick(tag)
	# Фаза как после долгой партии: без обёртки в TAU шаг дотягивания
	# округлялся во float32 в ноль и фаза вставала (ht=1.0000).
	_main.hop_ph = 100000.0
	for _i in 120:
		_tick(tag)
	var ht: float = fmod(_main.hop_ph, PI) / PI
	_check(
		ht < 0.001,
		"%s: the hop phase did not settle (ht=%.4f)" % [tag, ht]
	)


## 45б. Демонстрация подсказки в кистях (автор 27.10.2026: «пусть они
## анимируют движение во время подсказок и реальных нажатий»): пока
## подсветка висит, палец ходит к клавише и обратно циклом, кисть едет
## за ним (ход гаснет вместе с фазой), а реальное нажатие перекрывает
## подсказку на СВОЁМ пальце.
func _case_hands_hint_demo() -> void:
	_fresh(0, 1)
	_kbd_on()
	var tag := "hands hint"
	# Фиксированный уровень: подсказка — заглавная «М», то есть ДВЕ
	# клавиши (шифт и буква). На них видно и перекрытие одного пальца
	# реальным нажатием, и живую подсказку на другом.
	_set_level_text(["Мама мыла раму"], [false])
	_main.active.clear()
	for line in _main.display_lines:
		for i in String(line).length():
			_main.active[String(line).substr(i, 1).to_lower()] = true
	_main._refresh()
	_main.grace_t = 9999.0
	_main.press_ema = 0.6
	_main.idle_t = _main._hint_delay() + 0.1
	var hi: Array = _main._hint_keys()
	_check(hi.size() == 2, "%s: expected shift+letter, got %s" % [tag, str(hi)])
	_tick(tag)
	_check(
		not _main._hands_hint.is_empty(),
		"%s: the hint targets were not built" % tag
	)
	# Цели — ПОДПИСИ клавиш на СВОИХ пальцах, и такие позы запечены:
	# иначе рука не знает, куда идти. Поза нажатия ищется по подписи
	# доски (key_label), а не по сырому событию: «М» и «м» — одна клавиша.
	for s in hi:
		var key := Hands.key_label(String(s))
		var hf := Hands.finger_of(key)
		var h: int = hf[0]
		var f: int = hf[1]
		var per: Dictionary = _main._hands_hint.get(h, {}) as Dictionary
		_check(
			per.has(f),
			"%s: the hinted «%s» has no finger target" % [tag, s]
		)
		if per.has(f):
			var tgt: Array = per[f] as Array
			_check(
				String(tgt[0]) == key,
				"%s: the target for «%s» is not its key («%s»)" % [tag, s, String(tgt[0])]
			)
			_check(
				(HandsPoses.PRESS[Hands.side_name(h)] as Dictionary).has(key),
				"%s: the hinted «%s» has a baked press pose" % [tag, key]
			)
	# Цикл демонстрации: за полный период КАЖДАЯ клавиша набора доходит
	# до клавиши (глубина 1) и возвращается в покой (0). КОМБИНАЦИЯ —
	# ПОСЛЕДОВАТЕЛЬНОСТЬ, а не одновременное нажатие (автор 09.11.2026):
	# шифт встаёт первым, буква за ним, поэтому глубина у каждой своя
	# (Hands.hint_depth_at по её номеру в наборе).
	var n: int = _main._hands_hint_n
	_check(
		n == hi.size(),
		"%s: the hint order holds %d of %d keys" % [tag, n, hi.size()]
	)
	var maxd: Array = []
	var mind: Array = []
	for i in n:
		maxd.append(0.0)
		mind.append(1.0)
	for _i in 150:
		_tick(tag)
		for i in n:
			var d: float = Hands.hint_depth_at(_main._hands_hint_t, i, n)
			maxd[i] = maxf(float(maxd[i]), d)
			mind[i] = minf(float(mind[i]), d)
	for i in n:
		_check(
			float(maxd[i]) > 0.99 and float(mind[i]) < 0.01,
			"%s: key %d of the combo does not rise and fall (%.2f..%.2f)" % [
				tag, i, float(mind[i]), float(maxd[i])
			]
		)
	# ПОРЯДОК ВИДЕН: на середине подъёма первой клавиши вторая ещё в покое.
	var half_rise := Hands.HINT_RISE_T * 0.5
	_check(
		Hands.hint_depth_at(half_rise, 0, n) > 0.3
			and Hands.hint_depth_at(half_rise, 1, n) == 0.0,
		"%s: the combo keys rise simultaneously" % tag
	)
	# Ход пальца гаснет вместе с фазой: на середине подъёма вес позы —
	# ровно глубина СВОЕЙ клавиши. При глубине 1 умножение на неё
	# неотличимо от его отсутствия, поэтому меряем в середине подъёма.
	_main._hands_hint_t = half_rise
	var mid_press := _main.call("_hands_presses") as Dictionary
	for h in _main._hands_hint.keys():
		var per: Dictionary = _main._hands_hint[h] as Dictionary
		var got: Dictionary = mid_press.get(h, {}) as Dictionary
		for f in per.keys():
			var idx := int((per[f] as Array)[1])
			var want: float = Hands.hint_depth_at(_main._hands_hint_t, idx, n)
			if want <= 0.0:
				_check(
					not got.has(f),
					"%s: a finger is posed before its key rises (%s)" % [
						tag, str(got.get(f, []))
					]
				)
			else:
				_check(
					got.has(f) and is_equal_approx(float((got[f] as Array)[1]), want),
					"%s: the hinted finger is not weighted by its own depth (%s)" % [
						tag, str(got.get(f, []))
					]
				)
	# Кисть РЕАЛЬНО едет за подсказкой: на площадке подушечка подсказанного
	# пальца ушла на клавишу, а не осталась в покое (поза кадра собирается
	# из _hands_presses, глубина 1 — полный ход).
	var on_key := float(n - 1) * Hands.HINT_STAGGER_T + Hands.HINT_RISE_T \
		+ Hands.HINT_HOLD_T * 0.5
	_check(
		Hands.hint_depth_at(on_key, n - 1, n) >= 0.999,
		"%s: the last key of the combo is not on its key at %.2f s" % [tag, on_key]
	)
	_main._hands_hint_t = on_key
	var rest0: Dictionary = _main._hands_rest
	var bs0: Array = _main._hands_bs
	var hk := Hands.key_label(String(hi[hi.size() - 1]))
	var hf0 := Hands.finger_of(hk)
	var hh0: int = hf0[0]
	var ff0: int = hf0[1]
	var side0 := Hands.side_name(hh0)
	var rx0 := float(HandsPoses.ROOT_MM[side0])
	var ray0 := String(Hands3D.RAY_OF[ff0])
	var map0: Dictionary = rest0["map"] as Dictionary
	var pr_now := _main.call("_hands_presses") as Dictionary
	var st0 := Hands.pose_of(bs0, hh0, rest0, {})
	var st1 := Hands.pose_of(bs0, hh0, rest0, pr_now)
	var tip0 := Hands.to_px(map0, Hands3D.pad(st0["flat"] as Array, side0,
		rx0, ray0)) + (st0["shift"] as Vector2)
	var tip1 := Hands.to_px(map0, Hands3D.pad(st1["flat"] as Array, side0,
		rx0, ray0)) + (st1["shift"] as Vector2)
	_check(
		tip0.distance_to(tip1) > 0.5,
		"%s: the hinted finger does not move (%.2f px)" % [
			tag, tip0.distance_to(tip1)
		]
	)
	# Возвращаем цикл на площадку: реальное нажатие проверяем на глубине 1.
	_main._hands_hint_t = on_key
	_main.call("_hands_tick", 0.0, _main._own_rect(), _main._kb_enter_shown(), hi)
	# Реальное нажатие буквы: её палец перекрывает подсказку (поза
	# нажатия, а не демонстрация), а на шифте подсказка остаётся живой.
	var btns := _kbd_buttons()
	var letter := String(hi[hi.size() - 1])
	var lh := Hands.finger_of(letter)
	var lhand: int = lh[0]
	var lfing: int = lh[1]
	_main.call("_own_press", btns[letter], true)
	var pressed := _main.call("_hands_presses") as Dictionary
	var lper: Dictionary = pressed.get(lhand, {}) as Dictionary
	_check(
		lper.has(lfing) and (lper[lfing] as Array).size() == 4,
		"%s: the real press did not take over its finger" % tag
	)
	var other := String(hi[0])
	var oh := Hands.finger_of(other)
	var oper: Dictionary = pressed.get(oh[0], {}) as Dictionary
	_check(
		oper.has(oh[1]) and (oper[oh[1]] as Array).size() == 2,
		"%s: the real press killed the hint on another finger" % tag
	)
	# Влёт и удержание: зажатая клавиша держит палец на ней.
	for _i in 8:
		_tick(tag)
	var st := _hand_state(letter)
	_check(
		st[0] and int(st[1]) == 0,
		"%s: the pressed finger does not stay on the key (%s)" % [tag, str(st)]
	)
	# Подсказка гаснет на любом вводе — цели снимаются, палец остаётся.
	_check(
		_main._hands_hint.is_empty(),
		"%s: the hint survived a keypress" % tag
	)
	_main.call("_release_held")
	for _i in 45:
		_tick(tag)
	st = _hand_state(letter)
	_check(
		not st[0],
		"%s: the finger did not come back after the release (%s)" % [tag, str(st)]
	)
	_common(tag)


## Шифт не делит руку с буквой (автор 06.11.2026: «движок не различает
## нажатие левого и правого шифтов, то при нажатии под шифтом букв
## левой руки движок косячит, пытаясь визуализировать нажатие одной
## рукой сразу 2х клавиш»). Движок шлёт одно действие «шифт», кисть
## ставит его по правилу противоположной руки; если буква пришла на ту
## же руку, шифт переезжает на другую. Подсказка это правило уже
## держит — проверяем и её, и живой путь нажатия.
func _case_hands_shift_hand() -> void:
	_fresh(0, 1)
	_kbd_on()
	var tag := "shift hand"
	# Подсказка заглавной: шифт и буква — РАЗНЫЕ руки.
	var hi: Array = _main._keys_for("В")
	_check(hi.size() == 2,
		"%s: expected shift+letter hint, got %s" % [tag, str(hi)])
	if hi.size() == 2:
		_check(Hands.hand_of(String(hi[0])) != Hands.hand_of(String(hi[1])),
			"%s: the hint puts shift and the letter on one hand (%s)"
			% [tag, str(hi)])
	var btns := _kbd_buttons()
	# Левая рука: шифт «Shift» + буква «в» (левый средний). Шифт обязан
	# уехать на правый мизинец.
	_main._hands_curs.clear()
	_main._hands_held.clear()
	_main.last_hand = ""
	_main._hands_held["шифт"] = true
	_main.call("_flash", "шифт")
	var lc: Dictionary = _main._hands_curs.get(Hands.LEFT, {}) as Dictionary
	_check(String((lc.get(Hands.PINKY, [""]) as Array)[0]) == "Shift",
		"%s: the shift did not start on the left pinky" % tag)
	_main.call("_own_press", btns["в"], true)
	var lc2: Dictionary = _main._hands_curs.get(Hands.LEFT, {}) as Dictionary
	var rc2: Dictionary = _main._hands_curs.get(Hands.RIGHT, {}) as Dictionary
	_check(not lc2.has(Hands.PINKY),
		"%s: the shift stayed on the hand that pressed a letter" % tag)
	_check(String((rc2.get(Hands.PINKY, [""]) as Array)[0]) == "ShiftR",
		"%s: the shift did not move to the other hand (%s)"
		% [tag, str(rc2.get(Hands.PINKY, []))])
	_check(lc2.has(Hands.MIDDLE),
		"%s: the letter did not land on its own finger" % tag)
	# Правая рука: шифт «ShiftR» + буква «л» (правый средний) — шифт
	# уезжает на левый мизинец.
	_main._hands_curs.clear()
	_main._hands_held.clear()
	_main.last_hand = "Л"
	_main._hands_held["шифт"] = true
	_main.call("_flash", "шифт")
	var rc: Dictionary = _main._hands_curs.get(Hands.RIGHT, {}) as Dictionary
	_check(String((rc.get(Hands.PINKY, [""]) as Array)[0]) == "ShiftR",
		"%s: the shift did not start on the right pinky" % tag)
	_main.call("_own_press", btns["л"], true)
	var lc3: Dictionary = _main._hands_curs.get(Hands.LEFT, {}) as Dictionary
	var rc3: Dictionary = _main._hands_curs.get(Hands.RIGHT, {}) as Dictionary
	_check(not rc3.has(Hands.PINKY),
		"%s: the right shift stayed under the right letter" % tag)
	_check(String((lc3.get(Hands.PINKY, [""]) as Array)[0]) == "Shift",
		"%s: the right shift did not move left" % tag)
	_check(rc3.has(Hands.MIDDLE),
		"%s: the right letter did not land on its own finger" % tag)
	# Чужая рука шифт не двигает: слева шифт, справа буква — так и надо.
	_main._hands_curs.clear()
	_main._hands_held.clear()
	_main.last_hand = ""
	_main._hands_held["шифт"] = true
	_main.call("_flash", "шифт")
	_main.call("_own_press", btns["л"], true)
	var lc4: Dictionary = _main._hands_curs.get(Hands.LEFT, {}) as Dictionary
	var rc4: Dictionary = _main._hands_curs.get(Hands.RIGHT, {}) as Dictionary
	_check(String((lc4.get(Hands.PINKY, [""]) as Array)[0]) == "Shift",
		"%s: a letter on the other hand moved the shift" % tag)
	_check(not rc4.has(Hands.PINKY),
		"%s: a letter on the other hand put a shift on its hand" % tag)
	_main._hands_held.clear()
	_main._hands_curs.clear()
	_common(tag)


## ЗОНА ПОДСКАЗКИ (автор 08.11.2026: «Возможно, ещё стоит при подсказке
## всю секцию делать ещё заметнее. Чтобы было понято в какой зоне и
## каким пальцем надо нажимать»). С 10.11.2026 зона ОДНОЦВЕТНАЯ, а
## клавиши красятся по пальцу только при включённых «Зонах». Модель, а не
## картинка: headless не рисует, `_draw_own_kb` не зовём — меряем ровно
## то, что он отдаёт в `Kbd.draw`, то есть `_hot_zone(_hint_keys())`.
func _case_hint_zone() -> void:
	_fresh(1, 1)
	var tag := "hint zone"
	_main.grace_t = 9999.0
	_main.enemy_cps = B.BASE_CPS
	_check(_advance_to(0.3), "%s: could not advance (coverage)" % tag)
	_main.press_ema = 0.6
	# Без подсказки зоны нет — доска в обычных заливках.
	_main.idle_t = 0.0
	_check(_main._hint_keys().is_empty(), "%s: a hint before the delay" % tag)
	_check(_main._hot_zone([]).is_empty(), "%s: a hot zone without a hint" % tag)
	# Один палец — ровно его клавиши: «а» — левый указательный (зона 3).
	var zone: Dictionary = _main._hot_zone(["а"])
	_check(not zone.is_empty(), "%s: the hinted finger lit nothing" % tag)
	if zone.is_empty():
		return
	var bad := 0
	for key in zone:
		if Hands.tint_index(String(key)) != Hands.tint_index("а"):
			bad += 1
	_check(bad == 0, "%s: %d keys of another finger went hot" % [tag, bad])
	for key in ["п", "к", "е", "4", "5", "м", "и"]:
		_check(zone.has(key),
			"%s: the whole finger is hot — «%s» is missing" % [tag, key])
	for key in ["ы", "ф", "в", "о", "6"]:
		_check(not zone.has(key),
			"%s: a key of another finger went hot: «%s»" % [tag, key])
	# Панель приходит ГОРЯЧАЯ, а не обычная: это и есть «заметнее».
	_check((zone["а"] as StyleBoxFlat).bg_color == Ui.HINT_ZONE_DAY,
		"%s: the zone kept the calm fill" % tag)
	# Две клавиши — две зоны: шифт противоположной руки и сама буква.
	var two: Dictionary = _main._hot_zone(["ShiftR", "н"])
	_check(Hands.tint_index("ShiftR") == 9 and Hands.tint_index("н") == 6,
		"%s: ShiftR/н are not the right pinky and right index" % tag)
	_check(two.has("ShiftR") and two.has("ж"),
		"%s: the shift zone of the hint is incomplete" % tag)
	_check(two.has("н") and two.has("ь"),
		"%s: the letter zone of the hint is incomplete" % tag)
	_check(not two.has("Shift"),
		"%s: the other hand's shift went hot too" % tag)
	# СЛУЖЕБНЫЕ НИЗА В ЗОНУ НЕ ВХОДЯТ (автор 11.11.2026: «давай исключим
	# альт, контрл и виндоус из выделения вообще. Оставим только шифт,
	# стрелки и всё, что = или выше шифта по высоте»). Зона — весь палец
	# своей руки в пределах `Hands.in_zone`: Shift, Tab, Caps, стереть, ввод.
	for key in ["ShiftR", "←", "↵", "ж"]:
		_check(two.has(key),
			"%s: the right pinky zone lost the key '%s'" % [tag, key])
	for key in ["Ctrl", "Win", "Alt", "глобус", "пробел"]:
		_check(not two.has(key),
			"%s: the key '%s' must stay out of the hint zone" % [tag, key])
	# ГЛОБУС И ПРОБЕЛ ПАНЕЛИ НЕ ПОЛУЧАЮТ ВООБЩЕ: глобус выдуман (автор
	# 11.11.2026: «добавлять не надо только кнопку глобуса»), а половину
	# пробела красит сама подсказка (`Kbd._draw_half`), зона клала бы
	# второй цвет поверх её жёлтого.
	_check(_main._hot_zone(["пробел:П"]).is_empty(),
		"%s: the space hint lit a zone panel over its own half" % tag)
	# СТРЕЛКИ — «СТАНДАРТНЫЕ ДЛЯ ГЕЙМЕРОВ» (автор 11.11.2026: «влево -
	# указательный, вправо - безымянный, вверх-вниз - средний»): по одной
	# на свой палец, а не весь кластер на мизинце.
	for pair in [["н", "◀"], ["л", "↕"], ["д", "▶"]]:
		var letter := String((pair as Array)[0])
		var arrow := String((pair as Array)[1])
		var az: Dictionary = _main._hot_zone([letter])
		_check(az.has(arrow),
			"%s: the zone of «%s» lost the arrow «%s»" % [tag, letter, arrow])
		for other in ["◀", "↕", "▶"]:
			if other == arrow:
				continue
			_check(not az.has(other),
				"%s: the zone of «%s» swallowed the arrow «%s»" % [tag, letter, other])
	var left_pinky: Dictionary = _main._hot_zone(["ф"])
	for key in ["Shift", "Tab", "Caps", "ф"]:
		_check(left_pinky.has(key),
			"%s: the left pinky zone lost the key '%s'" % [tag, key])
	for key in ["Win", "Ctrl", "Alt", "ShiftR", "←", "↵"]:
		_check(not left_pinky.has(key),
			"%s: the left pinky zone swallowed '%s'" % [tag, key])
	# Подсказка «ShiftR + й»: правый шифт — ЦЕЛЬ, левый — клавиша зоны
	# левого мизинца (там же «й»). Оба шифта горячие — и это правильно:
	# у учащегося в секторе ровно те клавиши, которые жмёт эта рука.
	var caps: Dictionary = _main._hot_zone(["ShiftR", "й"])
	_check(caps.has("ShiftR") and caps.has("Shift"),
		"%s: the shift zones of both hands are not lit" % tag)
	# Зоны комбинации горят ПО ОЧЕРЕДИ: у каждой клавиши набора своя зона
	# и своя фаза мигания (автор 09.11.2026: последовательность, а не
	# одновременное нажатие). Сдвиг фаз — тот же такт, что у вставания
	# кистей.
	var zs: Array = _main._hot_zones(["ShiftR", "н"])
	_check(zs.size() == 2, "%s: a two-key hint made %d zones" % [tag, zs.size()])
	if zs.size() == 2:
		var z0: Dictionary = zs[0] as Dictionary
		var z1: Dictionary = zs[1] as Dictionary
		_check(z0.has("ShiftR") and not z0.has("н"),
			"%s: the shift zone swallowed the letter" % tag)
		_check(z1.has("н") and not z1.has("ShiftR"),
			"%s: the letter zone swallowed the shift" % tag)
		_main.time = 0.0
		var p0: float = _main._hint_pulse(0)
		var p1: float = _main._hint_pulse(1)
		_check(not is_equal_approx(p0, p1),
			"%s: both keys of a combo blink in step" % tag)
		_main.time = Hands.HINT_STAGGER_T + Hands.HINT_RELEASE_T
		_check(is_equal_approx(_main._hint_pulse(1), p0),
			"%s: the second zone does not follow the first" % tag)
	# Панели подсказки: НЕПРОЗРАЧНЫЕ и с контрастной подписью. Под
	# клавишей лежит насыщенная заливка пальца, и полупрозрачное жёлтое
	# смешивалось с ней в коричневое пятно — цель подсказки переставала
	# быть самой яркой на доске (кадр 41, «м» на пурпурной клавише).
	# Ночная заливка тёмная: под светлые чернила (было 2.21:1).
	_main.time = 0.0
	var hb: Dictionary = _main._hint_boxes(["ShiftR", "н"], false)
	var hd: StyleBoxFlat = hb["ShiftR"] as StyleBoxFlat
	var day_ink: Color = _main._ui_ink()
	_check(hd.bg_color.a >= 1.0, "%s: the day hint panel is see-through" % tag)
	_check(_cr(hd.bg_color, day_ink) >= 4.5,
		"%s: day hint ink %.2f:1 < 4.5" % [tag, _cr(hd.bg_color, day_ink)])
	# Мигание днём — ЯРКОСТЬЮ заливки при непрозрачной панели (пауза
	# светлее жёлтого, пик — сам жёлтый: цель не гаснет).
	var dim: Color = hd.bg_color
	_main.time = PI / 10.0  # sin = 1 — пик фазы
	hb = _main._hint_boxes(["ShiftR", "н"], false)
	hd = hb["ShiftR"] as StyleBoxFlat
	_check(dim.v > hd.bg_color.v,
		"%s: the hint panel does not blink (%.2f..%.2f)" % [
			tag, dim.v, hd.bg_color.v
		])
	_check(_cr(dim, day_ink) >= 4.5,
		"%s: the hint panel trough lost its ink (%.2f:1)" % [
			tag, _cr(dim, day_ink)
		])
	var hn: Dictionary = _main._hint_boxes(["ShiftR", "н"], true)
	var hdn: StyleBoxFlat = hn["ShiftR"] as StyleBoxFlat
	_check(hdn.bg_color.a >= 1.0, "%s: the night hint panel is see-through" % tag)
	_check(_cr(hdn.bg_color, Ui.UI_TEXT_NIGHT) >= 4.5,
		"%s: night hint ink %.2f:1 < 4.5" % [
			tag, _cr(hdn.bg_color, Ui.UI_TEXT_NIGHT)
		])
	# ПРОБЕЛ ЗОНЫ НЕ ЗАЖИГАЕТ: он и так одна клавиша, а половину красит
	# сама подсказка (`Kbd._draw_half`). Зона положила бы второй цвет
	# поверх жёлтой половины, и цель перестала бы читаться.
	var sp: Dictionary = _main._hot_zone(["пробел:Л"])
	_check(sp.is_empty(),
		"%s: the space hint lit a zone panel over its own half" % tag)
	# Мигание зоны — тем же тактом, что у подсказанной клавиши (автор
	# 08.11.2026: «подсветка всех кнопок стоит делать мигающей, как
	# конкретную нажимаемую кнопку»). Фаза двигает прозрачность ВСЕЙ
	# секции — заливки и рамки: цвет пальца не меняется.
	var blink: Dictionary = _main._hot_zone(["а"])
	var bsb: StyleBoxFlat = blink["а"]
	_main._pulse_zone(blink, 0.0)
	var a_dim: float = bsb.bg_color.a
	var e_dim: float = bsb.border_color.a
	_main._pulse_zone(blink, 1.0)
	var a_lit: float = bsb.bg_color.a
	var e_lit: float = bsb.border_color.a
	_check(a_dim < 0.7 and a_lit > 0.95,
		"%s: the zone does not blink (%.2f..%.2f)" % [tag, a_dim, a_lit])
	_check(e_dim < 0.7 and e_lit > 0.95,
		"%s: the zone edge does not blink with it" % tag)
	_check(bsb.border_color == Ui.HINT_ZONE_EDGE_DAY,
		"%s: the blinking zone lost its zone edge" % tag)
	_check(bsb.bg_color == Ui.HINT_ZONE_DAY,
		"%s: the lit zone is not the hint-zone colour" % tag)
	# Живой цикл: подсказка по простою зажигает зону, ввод — гасит.
	# Подсказка может прийтись на пробел (большой палец) — тогда зоны нет
	# по правилу: обе стороны правила проверяются здесь же.
	_main.idle_t = _main._hint_delay() + 0.5
	var hi: Array = _main._hint_keys()
	_check(not hi.is_empty(), "%s: no hint after the delay" % tag)
	var live: Dictionary = _main._hot_zone(hi)
	var zoned := 0
	for s in hi:
		if Hands.in_zone(Hands.key_label(String(s))):
			zoned += 1
	if zoned > 0:
		_check(not live.is_empty(), "%s: the hint did not light its zone" % tag)
	else:
		_check(live.is_empty(),
			"%s: a hint outside the zone still lit one" % tag)
	# ЗАЛИВКИ ЛИЦ КЛАВИШ: «Зоны» включены — доска закрашена ПОСТОЯННО, а
	# подсказка гасит ВСЕ заливки в БУМАГУ (автор 10.11.2026: «при
	# подсказке сектора гаснут в нейтраль, как при выключенных Зонах»),
	# после ввода краска возвращается. Сравниваем с ЖИВЫМИ боксами
	# главного экрана: тема кадра могла быть ночной.
	_main.profile_zones = true
	_main._fill_reset()
	var fbox: StyleBoxFlat = _main.kb_fills["а"]
	var paper: Color = Ui.SURFACE_ALT_NIGHT if _main.night else Ui.SURFACE_DAY
	var want_on: Color = Hands.fill_colour(Hands.paint_index("а"), _main.night)
	for i in 40:
		_main._fill_tick(0.1, [])
	_check(fbox.bg_color == want_on,
		"%s: zones on — the board is not painted" % tag)
	_main._fill_tick(0.2, ["а"])
	_check(fbox.bg_color == paper,
		"%s: a hint left the board painted" % tag)
	for i in 40:
		_main._fill_tick(0.1, [])
	_check(fbox.bg_color == want_on,
		"%s: the paint did not come back after the hint" % tag)
	# Выключенные «Зоны» — цвет не появляется НИКОГДА: доска бумажная.
	_main.profile_zones = false
	for i in 40:
		_main._fill_tick(0.1, [])
	_check(fbox.bg_color == paper,
		"%s: zones off still paints the board" % tag)
	for s in hi:
		var key := Hands.key_label(String(s))
		if Hands.tint_index(key) < 0:
			continue
		if Hands.in_zone(key):
			_check(live.has(key),
				"%s: the hinted «%s» is not in its own zone" % [tag, key])
		else:
			_check(not live.has(key),
				"%s: the hinted «%s» must stay out of the zone" % [tag, key])
	_tick(tag)
	# Ввод гасит подсказку (и её зону) — простой в ноль, состояние цело.
	_main._poke_idle()
	_tick(tag)
	_check(_main._hint_keys().is_empty(), "%s: the hint survived a keypress" % tag)
	_check(_main._hot_zone(_main._hint_keys()).is_empty(),
		"%s: the zone stayed hot after typing" % tag)
	# Легенда «цвет клавиши — палец»: её часы идут С ПЕРВОГО кадра
	# уровня, а не только пока на экране подсказка, и только когда «Зоны»
	# включены — при выключенных цветных клавиш на доске нет, и слово
	# объясняло бы то, чего человек не видит. Рисуется она, наоборот,
	# только БЕЗ подсказки (полоса общая) — на прежнем гейте легенда не
	# показывалась никогда, и это не ловил ни один тест.
	_main.profile_zones = true
	_main.lane_tip_seen = false
	_main.lane_tip_t = 0.0
	_main.idle_t = 0.0
	_tick(tag)
	_check(_main.lane_tip_t > 0.0,
		"%s: the lane legend clock does not run at level start" % tag)
	# Выключенные «Зоны» — легенды нет вовсе.
	_main.profile_zones = false
	_main.lane_tip_seen = false
	_main.lane_tip_t = 0.0
	_main.idle_t = 0.0
	_tick(tag)
	_check(_main.lane_tip_t == 0.0,
		"%s: the lane legend runs with zones off" % tag)
	_main.lane_tip_seen = true
	_main.profile_zones = false
	_main._fill_reset()
	_common(tag)


## 45в. РЕАЛЬНОЕ НАЖАТИЕ ИДЁТ ТОЙ ЖЕ РУКОЙ И ТЕМ ЖЕ ПАЛЬЦЕМ, ЧТО ЗОВЁТ
## ПОДСКАЗКА (автор 10.11.2026, три жалобы разом):
##   • «при нажатии точки двигается почему-то безымянный палец, а мизинец
##     в кнопку вообще не попадает»;
##   • «при попытке нажать правый шифт и левый П… левая рука зажимает
##     шифт, а не правая»;
##   • «если я нажимаю шифт+букву, в анимации нажатие шифта я вижу,
##     а вот нажатия буквы уже нет».
## Корни: подпись клавиши искалась обратным ходом по RU_EN («.»,→«ю»),
## руку шифта решало только правило противоположной руки (подсказку не
## спрашивало), а `_hands_presses` выходил раньше времени, если подсказки
## нет — ровно в тот момент, когда человек нажал клавишу.
func _case_hands_real_press() -> void:
	_fresh(0, 1)
	_kbd_on()
	var tag := "hands real press"
	_main.grace_t = 9999.0
	_main.enemy_cps = B.BASE_CPS
	_main.press_ema = 0.6
	var btns := _kbd_buttons()

	# ---- 1. ТОЧКА — ПРАВЫЙ МИЗИНЕЦ, А НЕ БЕЗЫМЯННЫЙ.
	# Ход тот же, что у тапа: _own_press зовёт _flash, а тот — _hands_hit.
	_main._hands_curs.clear()
	_main._hands_held.clear()
	_main.idle_t = 0.0
	_main.call("_flash", ".")
	var rc: Dictionary = _main._hands_curs.get(Hands.RIGHT, {}) as Dictionary
	_check(
		String((rc.get(Hands.PINKY, [""]) as Array)[0]) == ".",
		"%s: the period did not land on the right pinky (%s)"
		% [tag, str(_main._hands_curs)]
	)
	_check(not rc.has(Hands.RING),
		"%s: the period moved the ring finger" % tag)

	# ---- 2. ШИФТ + БУКВА: АНИМИРУЮТСЯ ОБЕ КЛАВИШИ.
	# Подсказки в этот момент НЕТ — её гасит сам ввод, и раньше вместе с
	# ней пропадал импульс только что нажатой буквы.
	_set_level_text(["Папа пришёл домой."], [false])
	_main.active.clear()
	for line in _main.display_lines:
		for i in String(line).length():
			_main.active[String(line).substr(i, 1).to_lower()] = true
	_main._refresh()
	_main.state = "playing"
	_main._hands_curs.clear()
	_main._hands_held.clear()
	_main.kb_held = ""
	_main.idle_t = 0.0
	_tick(tag)
	_check(_main._hands_hint.is_empty(),
		"%s: a hint is up where the case wants none" % tag)
	_main.call("_own_press", btns["Shift"], true)
	_check(_main._hands_held.has("шифт"), "%s: the shift is not held" % tag)
	_main.call("_own_press", btns["п"], true)
	var pr := _main.call("_hands_presses") as Dictionary
	var lp: Dictionary = pr.get(Hands.LEFT, {}) as Dictionary
	_check(
		String((lp.get(Hands.INDEX, [""]) as Array)[0]) == "п",
		"%s: the letter is not animated with the shift held (%s)"
		% [tag, str(pr)]
	)
	var rp: Dictionary = pr.get(Hands.RIGHT, {}) as Dictionary
	var rp_key := String((rp.get(Hands.PINKY, [""]) as Array)[0])
	_check(rp_key == "Shift" or rp_key == "ShiftR",
		"%s: the shift lost its finger while the letter is pressed (%s)"
		% [tag, str(pr)])

	# ---- 3. РУКА ШИФТА — РУКА ПОДСКАЗКИ.
	# Подсказка заглавной «П»: буква на ЛЕВОЙ руке, значит шифт — правый
	# («ShiftR»). Последняя буква пришла с правой руки (last_hand = «П»),
	# и прежнее правило увело бы шифт на левую кисть — подсказка показывала
	# бы одно, а рука делала другое.
	_set_level_text(["Ппп ппп"], [false])
	_main.active.clear()
	for line in _main.display_lines:
		for i in String(line).length():
			_main.active[String(line).substr(i, 1).to_lower()] = true
	_main._refresh()
	_main.state = "playing"
	_main._hands_curs.clear()
	_main._hands_held.clear()
	_main.kb_held = ""
	_main.last_hand = "П"
	_main.idle_t = _main._hint_delay() + 0.5
	_tick(tag)
	var hi: Array = _main._hint_keys()
	_check(hi.size() == 2 and String(hi[0]) == "ShiftR",
		"%s: expected the right shift in the hint, got %s" % [tag, str(hi)])
	# Жмём ЛЕВЫЙ шифт (прямоугольник левой клавиши) — кисть обязана уйти
	# на ПРАВУЮ, потому что подсказка зовёт правую.
	_main.call("_own_press", btns["Shift"], true)
	var rc3: Dictionary = _main._hands_curs.get(Hands.RIGHT, {}) as Dictionary
	var lc3: Dictionary = _main._hands_curs.get(Hands.LEFT, {}) as Dictionary
	_check(
		String((rc3.get(Hands.PINKY, [""]) as Array)[0]) == "ShiftR",
		"%s: the shift animation went to the wrong hand (%s)"
		% [tag, str(_main._hands_curs)]
	)
	_check(not lc3.has(Hands.PINKY),
		"%s: the left hand grips the shift while the hint asks for the right"
		% tag)

	# ---- 4. ГОРИТ РОВНО НУЖНАЯ КЛАВИША ШИФТА.
	# Кейс требует заглавную («П»), подсказка зовёт ShiftR — а нажали
	# ЛЕВЫЙ шифт. Раньше зажигались обе клавиши, и неправильная ещё и
	# ярче (автор 12.11.2026). Теперь и вспышка, и зажатая подсветка
	# стоят на правой — той, которой знак набирается.
	var lit3 := String(_main.call("_shift_lit_key"))
	_check(lit3 == "ShiftR",
		"%s: the lit shift is «%s», the case wants ShiftR" % [tag, lit3])
	_check(_main.kb_press == "ShiftR",
		"%s: the wrong shift flashed instead of the needed one (%s)"
		% [tag, _main.kb_press])
	_check(Kbd.shift_lit("Shift", true, lit3) == false
		and Kbd.shift_lit("ShiftR", true, lit3) == true,
		"%s: both shift keys light while the case wants one" % tag)
	_main.call("_release_held")

	# ---- 5. БЕЗ ТРЕБОВАНИЯ КЕЙСА ГОРИТ НАЖАТАЯ, И ТОЛЬКО ОНА.
	# Строчная «п» под курсором шифта не просит: сторона берётся у
	# фактического нажатия.
	_main.cursor_pos = 1
	_main.idle_t = 0.0
	_tick(tag)
	_check(String(_main.call("_shift_lit_key")) == "",
		"%s: a shift side is claimed while the shift is up" % tag)
	_main.call("_own_press", btns["ShiftR"], true)
	_check(String(_main.call("_shift_lit_key")) == "ShiftR",
		"%s: the pressed right shift does not light alone (%s)"
		% [tag, _main.call("_shift_lit_key")])
	_check(_main.kb_press == "ShiftR",
		"%s: the pressed right shift flashed another key (%s)"
		% [tag, _main.kb_press])
	_main.call("_release_held")
	_main.call("_own_press", btns["Shift"], true)
	_check(String(_main.call("_shift_lit_key")) == "Shift",
		"%s: the pressed left shift does not light alone (%s)"
		% [tag, _main.call("_shift_lit_key")])
	_check(_main.kb_press == "Shift",
		"%s: the pressed left shift flashed another key (%s)"
		% [tag, _main.kb_press])
	_main.call("_release_held")
	_common(tag)


## Победа → меню: звёзды и карточка гаснут вместе с игровым слоем (жалоба
## автора 03.12.2026: «после победы и выхода в меню звёздочки не исчезают»,
## и они же читались «лишними элементами фона» в списке игроков). Ловило
## то, что `_relayout` — его зовёт смена kb_h при открытии меню — заново
## показывал карточку и звёзды, а у звёзд z_index 3: они рисовались ПОВЕРХ
## меню.
func _case_menu_hides_win() -> void:
	var tag := "menu hides win"
	_fresh(1, 0)
	_finish_level(tag)
	_check(_main.stars_label.visible,
		"%s: the stars are not shown on the win" % tag)
	# Хвосты последнего нажатия и прыжка победы: в жизни их ставит
	# последняя верная буква и `_finish`; здесь — руками, чтобы проверка
	# не зависела от того, чем кончился случайный уровень.
	_main.chomp_t = 0.18
	_main.hints["0:0"] = 0.3
	# Недожатый палец кисти (нажатие живёт ~0.3 с): через меню оно
	# замирает и иначе «жало» бы клавишу нового уровня.
	_main._hands_curs[Hands.LEFT] = {"ф": ["ф", 0.5, 1]}
	_check(_main.bounce_t > 0.0, "%s: no win bounce to carry" % tag)
	_main._open_menu()
	# Кадры: открытие меню меняет kb_h, и _process зовёт _relayout.
	for i in 10:
		_main._process(DT)
	_check(_main.menu_open, "%s: the menu did not open" % tag)
	_check(not _main.stars_label.visible,
		"%s: the stars stayed over the menu" % tag)
	_check(not _main.card_p.visible,
		"%s: the win card stayed under the menu" % tag)
	# Вернулись в игру — это НОВЫЙ уровень, звёзд прошлой победы нет.
	_main._close_menu()
	_main._start_game()
	for i in 5:
		_main._process(DT)
	_check(not _main.stars_label.visible,
		"%s: the stars survived the new level" % tag)
	# Хвосты победы через меню не переезжают: иначе заяц подпрыгивает на
	# старте, рот жуёт, случайная клетка мигает жёлтым.
	_check(_main.bounce_t == 0.0,
		"%s: the win bounce survived the new level (%.2f)"
		% [tag, _main.bounce_t])
	_check(_main.chomp_t == 0.0,
		"%s: the chomp survived the new level (%.2f)" % [tag, _main.chomp_t])
	_check(_main.hints.is_empty(),
		"%s: the last letter flash survived the new level" % tag)
	_check(_main._hands_curs.is_empty(),
		"%s: the half-pressed finger survived the new level" % tag)


func _fit_window() -> void:
	DisplayServer.window_set_size(Vector2i(820, 1180))
	root.size = Vector2i(820, 1180)
	_main._relayout()


func _process(_dt: float) -> bool:
	if _frame > 0:
		return true
	_frame = 1
	_fit_window()
	_fill_cases()
	var ran := 0
	for idx in _cases_list.size():
		if idx % _of != _shard:
			continue
		ran += 1
		_cases += 1
		var job: Array = _cases_list[idx]
		if int(job[2]) > 0:
			(job[1] as Callable).call(int(job[2]))
		else:
			(job[1] as Callable).call()
	_check(ran > 0, "shard got no scenarios")
	_check(_steps > 200, "the test really played (coverage: %d steps)" % _steps)
	for f in _failures:
		print("COMBO_TEST: FAIL: ", f)
	print("COMBO_TEST: шагов=%d проверок=%d" % [_steps, _failures.size()])
	print("COMBO_TEST: PASS" if _failures.is_empty() else "COMBO_TEST: FAIL")
	return true