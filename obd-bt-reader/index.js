#!/usr/bin/env node
// Чтение кодов ошибок (DTC) через ELM327 Bluetooth OBD-II адаптер.
// Адаптер должен быть спарен с компьютером и доступен как последовательный порт
// (Windows: COMx, Linux: /dev/rfcomm0, macOS: /dev/tty.OBDII-...).

import { SerialPort } from 'serialport';

const args = process.argv.slice(2);

function argValue(flag) {
  const i = args.indexOf(flag);
  return i !== -1 ? args[i + 1] : undefined;
}

if (args.includes('--help') || args.includes('-h')) {
  console.log(`Использование: node index.js [опции]

Опции:
  --list              показать доступные последовательные порты и выйти
  --port <путь>       порт адаптера (COM5, /dev/rfcomm0, ...). Без флага — автопоиск
  --baud <скорость>   скорость порта (по умолчанию 38400, иногда нужно 9600 или 115200)
  --clear             стереть коды ошибок и погасить Check Engine (режим 04)
  -h, --help          эта справка`);
  process.exit(0);
}

if (args.includes('--list')) {
  const ports = await SerialPort.list();
  if (!ports.length) {
    console.log('Порты не найдены. Проверьте, что адаптер спарен по Bluetooth.');
  } else {
    for (const p of ports) {
      console.log(`${p.path}\t${p.manufacturer || ''} ${p.friendlyName || ''}`.trim());
    }
  }
  process.exit(0);
}

const baudRate = parseInt(argValue('--baud') || '38400', 10);
let portPath = argValue('--port');

if (!portPath) {
  const ports = await SerialPort.list();
  const candidate = ports.find((p) =>
    /obd|elm|rfcomm|bluetooth/i.test(`${p.path} ${p.manufacturer || ''} ${p.friendlyName || ''}`)
  );
  if (!candidate) {
    console.error('Не удалось автоматически найти порт адаптера.');
    console.error('Запустите с --list чтобы увидеть порты, затем укажите --port <путь>.');
    process.exit(1);
  }
  portPath = candidate.path;
  console.log(`Автовыбор порта: ${portPath}`);
}

const port = new SerialPort({ path: portPath, baudRate, autoOpen: false });

function openPort() {
  return new Promise((resolve, reject) => {
    port.open((err) => (err ? reject(err) : resolve()));
  });
}

// Отправляет команду и ждёт ответа до символа '>' (приглашение ELM327)
function send(cmd, timeoutMs = 8000) {
  return new Promise((resolve, reject) => {
    let buf = '';
    const timer = setTimeout(() => {
      port.off('data', onData);
      reject(new Error(`Таймаут ожидания ответа на "${cmd}" (получено: "${buf.trim()}")`));
    }, timeoutMs);
    const onData = (chunk) => {
      buf += chunk.toString('ascii');
      if (buf.includes('>')) {
        clearTimeout(timer);
        port.off('data', onData);
        resolve(buf.replace(/>/g, '').trim());
      }
    };
    port.on('data', onData);
    port.write(cmd + '\r', (err) => {
      if (err) {
        clearTimeout(timer);
        port.off('data', onData);
        reject(err);
      }
    });
  });
}

// Разбор ответа режима 03/07/0A в список DTC ("P0133", "C1234", ...)
function parseDtcResponse(raw, responsePrefix) {
  const codes = [];
  const cleaned = raw
    .toUpperCase()
    .replace(/SEARCHING\.*/g, ' ')
    .replace(/[\r\n]+/g, ' ');

  if (/NO DATA|UNABLE TO CONNECT|CAN ERROR|BUS INIT.*ERROR/i.test(cleaned)) {
    return { codes, error: cleaned.trim() };
  }

  // Собираем все hex-байты после каждого вхождения префикса ответа (43/47/4A)
  const hex = cleaned.replace(/[^0-9A-F]/g, ' ').trim();
  const tokens = hex.split(/\s+/).join('');
  const idx = tokens.indexOf(responsePrefix);
  if (idx === -1) return { codes };

  let payload = tokens
    .split(responsePrefix)
    .slice(1)
    .join('')
    .replace(new RegExp(responsePrefix, 'g'), '');

  const bytes = [];
  for (let i = 0; i + 1 < payload.length; i += 2) {
    bytes.push(parseInt(payload.slice(i, i + 2), 16));
  }

  // На CAN-протоколах первый байт — количество DTC; на старых его нет
  let start = 0;
  if (bytes.length % 2 === 1 || (bytes.length > 0 && bytes[0] * 2 === bytes.length - 1)) {
    start = 1;
  }

  const letters = ['P', 'C', 'B', 'U'];
  for (let i = start; i + 1 < bytes.length; i += 2) {
    const a = bytes[i];
    const b = bytes[i + 1];
    if (a === 0 && b === 0) continue;
    const code =
      letters[(a >> 6) & 0x03] +
      ((a >> 4) & 0x03).toString() +
      (a & 0x0f).toString(16).toUpperCase() +
      ((b >> 4) & 0x0f).toString(16).toUpperCase() +
      (b & 0x0f).toString(16).toUpperCase();
    codes.push(code);
  }
  return { codes };
}

try {
  console.log(`Подключение к ${portPath} (${baudRate} бод)...`);
  await openPort();

  console.log('Инициализация ELM327...');
  const reset = await send('ATZ', 12000);
  console.log(`  Адаптер: ${reset.replace(/\s+/g, ' ').trim() || '(нет версии)'}`);
  await send('ATE0'); // эхо выкл
  await send('ATL0'); // перевод строки выкл
  await send('ATS0'); // пробелы выкл
  await send('ATH0'); // заголовки выкл
  await send('ATSP0'); // автоопределение протокола

  // Проверка связи с ЭБУ (режим 01 PID 00)
  console.log('Связь с ЭБУ автомобиля (включите зажигание)...');
  const probe = await send('0100', 15000);
  if (/UNABLE TO CONNECT|NO DATA/i.test(probe)) {
    throw new Error(
      `Нет связи с ЭБУ: "${probe.replace(/\s+/g, ' ')}". Проверьте зажигание и посадку адаптера в разъём OBD.`
    );
  }
  const proto = await send('ATDPN');
  console.log(`  Протокол: ${proto.replace(/\s+/g, ' ').trim()}`);

  if (args.includes('--clear')) {
    console.log('Стирание кодов ошибок (режим 04)...');
    const res = await send('04', 15000);
    if (/44/.test(res)) {
      console.log('Коды стёрты, лампа Check Engine сброшена.');
    } else {
      console.log(`Ответ ЭБУ: ${res.replace(/\s+/g, ' ')}`);
    }
    process.exit(0);
  }

  const modes = [
    { cmd: '03', prefix: '43', title: 'Сохранённые ошибки (Check Engine)' },
    { cmd: '07', prefix: '47', title: 'Ожидающие ошибки (появились, но ещё не подтверждены)' },
    { cmd: '0A', prefix: '4A', title: 'Постоянные ошибки (не стираются вручную)' },
  ];

  let total = 0;
  for (const m of modes) {
    let raw;
    try {
      raw = await send(m.cmd, 15000);
    } catch (e) {
      console.log(`\n${m.title}: не удалось получить (${e.message})`);
      continue;
    }
    const { codes, error } = parseDtcResponse(raw, m.prefix);
    console.log(`\n${m.title}:`);
    if (error) {
      console.log(`  ${error}`);
    } else if (!codes.length) {
      console.log('  нет');
    } else {
      total += codes.length;
      for (const c of codes) {
        console.log(`  ${c}  https://www.google.com/search?q=${c}+obd+code`);
      }
    }
  }

  console.log(
    total
      ? `\nВсего кодов: ${total}. Для стирания запустите с флагом --clear.`
      : '\nОшибок не найдено.'
  );
  process.exit(0);
} catch (err) {
  console.error(`Ошибка: ${err.message}`);
  process.exit(1);
} finally {
  if (port.isOpen) port.close();
}
