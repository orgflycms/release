# Темы витрины

> **С версии 0.6.0.** На магазине 0.5.0 и старше карточки «Тема витрины» в
> настройках нет: сначала обновите движок до 0.6.0.

Тема меняет, как выглядит витрина: шапку, подвал, карточки товаров, корзину,
оформление, личный кабинет. Админка, вход владельца, мастер установки,
экран лицензии и письма темой **не меняются**: сломанная тема не
помешает вам войти и починить её.

> **Тема — доверенный код, как плагин.** Её ставит владелец магазина, и её
> JavaScript работает на том же домене, что витрина и админка. Если вы вошли
> как владелец и открыли витрину, JS темы может обращаться к `/admin/*` с
> вашей сессией и читать ответы. Ставьте темы только от авторов, которым
> доверяете. Отдельные шаблоны и папка статики защищают админку от ошибок
> вёрстки темы, но **не** изолируют браузерную сессию от вредоносного JS.

Тема — папка `/opt/flycms/theme` рядом с данными магазина. Папки нет или она
пуста — работает встроенная витрина. Любой файл темы необязателен: чего нет,
берётся из движка. Можно положить один файл, например только
`html/pages/thanks.tmpl`, — остальное останется встроенным.

## Быстрый старт: цвета, шрифт, скругления

Стили витрины построены на CSS-переменных, поэтому цвета и шрифт меняются
без сборки Tailwind. Нужно два файла.

`/opt/flycms/theme/static/theme.css`:

```css
:root {
  --color-paper: #fffaf3;   /* фон страницы */
  --color-card:  #ffffff;   /* карточки, шапка, подвал */
  --color-ink:   #1f2a44;   /* заголовки и кнопки */
  --color-line:  #eadfce;   /* границы */
  --font-sans:   "Georgia", serif;
  --radius-xs:   2px;
}
```

`/opt/flycms/theme/html/shop.tmpl` — копия встроенной обёртки (файл
`assets/html/shop.tmpl` из исходников ядра, которые идут с лицензией) с одной
добавленной строкой после `style.css`:

```html
<link rel="stylesheet" href="/static/css/style.css">
<link rel="stylesheet" href="/static/theme/theme.css">
```

Примените: **Система → Настройки → «Тема витрины» → «Перечитать тему»**.

Доступные переменные: `--color-paper`, `--color-card`, `--color-head`,
`--color-hover`, `--color-line`, `--color-hair`, `--color-ink`,
`--color-ink-2`, `--color-body`, `--color-muted`, `--color-faint`,
`--color-dim`, `--color-ok`, `--color-warn`, `--color-star`, `--font-sans`,
`--font-mono`, `--radius-xs`, `--radius-sm`, `--radius-md`, `--radius-2xl`.
Они только добавляются: в следующих версиях существующие не пропадут.

## Структура папки

```text
/opt/flycms/theme/
├── html/
│   ├── shop.tmpl                    обёртка: {{define "shop"}}
│   ├── partials/shop/
│   │   ├── pic.tmpl                 {{define "shop:pic"}} — плитка картинки товара
│   │   ├── account.tmpl             account:tabs, account:notice
│   │   ├── auth.tmpl                auth:hidden, auth:notice, auth:mail, auth:code, auth:resend
│   │   ├── checkout_form.tmpl       shop:checkout_form, shop:field
│   │   └── <своё>.tmpl              любые свои блоки: буквы a–z, цифры, «_»
│   └── pages/<страница>.tmpl        каждая определяет {{define "page:content"}}
└── static/                          отдаётся по /static/theme/<путь>
```

Файл берётся из темы целиком или целиком из движка — поверх не
накладывается. Поэтому пустой `{{define "auth:mail"}}{{end}}` в вашем
`partials/shop/auth.tmpl` действительно прячет блок, а `shop:pic` не пропадает,
если вы заменили только `shop.tmpl`.

Всё остальное в `html/` (например `base.tmpl`, `pages/login.tmpl`, `email/*`)
не читается — это предупреждение в карточке темы.

### Страницы витрины

| Файл | Адреса | Данные |
|---|---|---|
| `catalog` | `/`, `/c/…`, `/search` | `CatalogPage` |
| `product` | `/p/{slug}` | `ProductPage` |
| `cart` | `/cart` | `CartPage` |
| `checkout` | `/checkout`, пересчёт и ошибки формы | `CheckoutPage` |
| `thanks` | `/thanks/{token}` | `ThanksPage` |
| `content` | `/page/{slug}` | `ContentPage` |
| `notfound` | 404 на витрине | `ContentPage` |
| `auth_login`, `auth_register`, `auth_activate`, `auth_restore`, `auth_restore_confirm` | `/auth/…` | `CustomerAuthPage` |
| `account_orders`, `account_order`, `account_profile`, `account_security`, `account_email` | `/account/…` | `AccountPage` |

Общие поля есть на всех страницах: `Title`, `ShopName`, `Contact`, `Meta`,
`OGImage`, `Canonical`, `NoIndex`, `JSONLD`, `HeadHTML`, `CSRF`,
`CustomerName`, `CartCount`, `SearchQuery`, `FooterPages`. Остальные поля —
в структурах страниц; смотрите шаблоны ядра как образец:

- `CatalogPage`: `Heading`, `Crumbs`, `Categories`, `Current`, `Filters`,
  `MinPrice`, `MaxPrice`, `Sort`, `Sorts`, `Products`, `Total`, `Page`,
  `Last`, `PrevHref`, `NextHref`, `Filtered`;
- `ProductPage`: поля товара (`Name`, `Price`, `Image`, …), `Gallery`,
  `Crumbs`, `Description`, `Offers`, `Props`, `Availability`, `CanBuy`,
  `Preorder`, `Delivery`, `QtyMin`, `QtyStep`, `Bundle`, `Similar`,
  `CrossSell`;
- `CartPage`: `Message`, `Items`, `Subtotal`, `Discount`, `Total`, `Notes`,
  `Code`, `PromoField`, `Error`;
- `CheckoutPage`: `PolicyHref`, `Items`, `Subtotal`, `Discount`, `Delivery`,
  `Total`, `Notes`, `PayerTypes`, `Groups`, `Deliveries`, `Payments`,
  `Consent`, `ConsentText`, `Error`, `Notice`, `TotalShown`, `Shown`;
- `ThanksPage`: `Number`, `Total`, `Status`, `Delivery`, `Payment`,
  `PaymentNote`, `PayHref`, `PayLabel`, `PayError`;
- `ContentPage`: `Heading`, `Body`;
- `CustomerAuthPage`: `Next`, `Challenge`, `Email`, `Name`, `Error`,
  `Message`, `Ready`;
- `AccountPage`: `Section`, `Error`, `Message`, `Challenge`, `Status`,
  `Customer`, `Orders`, `Order`, `Events`, `Statuses`, `Page`, `Previous`,
  `NextPage`, `More`, `PayLinks`.

### Функции шаблонов

- `now` — текущее время: `{{now.Year}}`;
- `dict "Ключ" значение …` — именованные аргументы вложенного шаблона:
  `{{template "x" (dict "A" 1 "B" 2)}}`; нечётное число аргументов или
  ключ не строкой — ошибка шаблона;
- `money сумма "RUB"` — сумма строкой, например «1 234,56 ₽»;
- `date время` — дата по-русски в часовом поясе магазина.

Это контракт: поля страниц, функции и имена переменных только добавляются,
не удаляются и не переименовываются. Новая возможность ядра появляется во
встроенных шаблонах; в вашей копии её нет, пока вы не перенесёте её сами —
смотрите описание релиза.

## Что нельзя сломать

Речь ниже об ошибках и ограничениях вёрстки: они не ломают вход и админку и
не мешают покупателям. От намеренно вредоносного JS темы это не защищает —
см. предупреждение о доверии в начале.

1. **SEO и счётчики в `<head>`** — сохраните в `shop.tmpl`:
   `{{if .NoIndex}}<meta name="robots" content="noindex, follow">{{end}}`,
   `{{if .Meta}}<meta name="description" content="{{.Meta}}">{{end}}`,
   `{{if .OGImage}}…og:image…{{end}}`, `{{if .Canonical}}<link rel="canonical" …>{{end}}`,
   `{{if .JSONLD}}<script type="application/ld+json">{{.JSONLD}}</script>{{end}}`
   и `{{.HeadHTML}}` — через него работают счётчики из настроек.
2. **Формы** — в каждой POST-форме `<input type="hidden" name="csrf" value="{{.CSRF}}">`.
   В форме оформления сохраните скрытые `delivery_shown` (`{{.Shown}}`) и
   `total_shown` (`{{.TotalShown}}`) — без них покупатель не защищён от
   смены цены на лету — и кнопку пересчёта
   `formaction="/checkout/calc" formnovalidate`. «Оплатить» — ссылка
   `<a href="{{.PayHref}}">`, а не форма: политика запрещает отправку формы
   на чужой адрес.
3. **Строгая CSP** — витрина работает с `script-src 'self'` и
   `style-src 'self'`. Нельзя: `<script>` без `src`, `<style>`, `style="…"`,
   `onclick=…`. Стили и скрипты — файлами в `static/` и подключение через
   `/static/theme/…`; шрифты и значки — свои файлы, не CDN. Нарушение не
   ломает загрузку темы, но браузер выбросит такой код, поэтому карточка темы
   показывает предупреждение с файлом и строкой.
4. **Лупа и лайтбокс** — если оставляете встроенный `/static/js/shop.js`,
   сохраните `<dialog class="lightbox">` в `shop.tmpl` и классы `.shot`,
   `.shot-open`, `.shot-zoom`, `#shot-N` в `product.tmpl`; иначе подключите
   свой скрипт.

### Статика темы

Файлы из `static/` отдаются по `/static/theme/<путь>`. Разрешены расширения
`.css .js .svg .webmanifest .woff2 .woff .ttf .webp .png .jpg .jpeg .gif .avif .ico`;
остальные (`.html`, `.xml`, `.json`, `.tmpl`, без расширения) пропускаются с
предупреждением и отвечают 404. Файлы кэшируются на 5 минут, у каждого свой
`ETag`, текстовые сжаты. Файлы темы не могут подменить `/static/css/style.css`,
`/static/js/admin.js` и прочие файлы движка — они лежат отдельно; но JS темы
по-прежнему выполняется в том же origin, что и админка (см. предупреждение
о доверии).

Скрытые файлы и папки (`.git`, `.env`) пропускаются: папку темы можно вести
как git-репозиторий.

## Применить изменения

- **Кнопка**: Система → Настройки → «Тема витрины» → «Перечитать тему».
- **Сигнал**: `sudo systemctl kill -s HUP flycms` — удобно для деплоя
  (`rsync -a --delete ./theme/ сервер:/opt/flycms/theme/`) и для вёрстки
  вживую (`watchexec -w theme --signal SIGHUP`).
- Перезапуск службы тоже читает тему.

Если тема не собирается, **покупатели ничего не замечают**: пока вы не
исправили ошибку, витрина остаётся на последней рабочей версии. Причина —
файл, строка и описание — в карточке «Тема витрины» и предупреждением на
сводке. Тема проверяется при загрузке: все 17 страниц пробно
отрисовываются, поэтому опечатка в имени поля (`.Pric`) или вызов
несуществующего блока находятся сразу. Тема не загрузится и в том случае,
если страница при пробном рендере даёт больше 4 МиБ вывода (например,
`{{range}}` на огромном числе итераций). Если шаблон темы всё же упал на
редких данных или превысил предел на запросе, покупатель получит эту
страницу встроенным шаблоном, а не ошибку 500, и владелец увидит причину в
карточке.

## Ограничения

- Папка темы: не символическая ссылка; внутри — ни ссылок, ни устройств,
  каналов и сокетов (тема не загрузится). Не больше 256 файлов, шаблон — до
  1 МиБ, файл статики — до 8 МиБ, вся тема — до 32 МиБ (считается фактически
  прочитанное). Одна готовая страница витрины — не больше 4 МиБ.
- Не размещайте тему в `/home` и `/root`: служба магазина запускается с
  `ProtectHome=true` и этих папок не видит.
- Служба только читает тему: установщик создаёт `/opt/flycms/theme` с
  владельцем `root` и правами `0755`. Выдайте права своей группе деплоя, если
  заливаете файлы не от root; при обновлении установщик их не меняет.
- Путь задаёт `FLYCMS_THEME` в `/etc/flycms.env`; пустое значение
  (`FLYCMS_THEME=`) отключает тему совсем.
- В демо-магазине (demo.flycms.com) тема не подключается.
