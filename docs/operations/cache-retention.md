# Очистка кеша и счётчиков входа

Счётчики неудачных входов хранятся в PostgreSQL и перестают действовать через
три минуты с первой ошибки. Каждые 15 минут таймер удаляет истёкшие счётчики
через `LoginFailureCounter.prune_expired!` и очищает истёкшие записи файлового
кеша через `Rails.cache.cleanup` внутри web-контейнера.

Workflow выпуска публикует unit-файлы в атомарно переключаемом каталоге
`/root/projects/leave-desk/current`. После успешного внутреннего health check
он вместе с backup unit-файлами устанавливает файлы в systemd, выполняет
`daemon-reload`, включает и перезапускает оба timer, затем делает пробный
запуск cache service. При сбое шага выпуск завершается с ошибкой. Для ручного
восстановления используйте:

```sh
cd /root/projects/leave-desk
install -m 0644 current/leave-desk-cache-cleanup.service /etc/systemd/system/
install -m 0644 current/leave-desk-cache-cleanup.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now leave-desk-cache-cleanup.timer
systemctl restart leave-desk-cache-cleanup.timer
systemctl is-enabled leave-desk-cache-cleanup.timer
systemctl is-active leave-desk-cache-cleanup.timer
systemctl list-timers --all leave-desk-cache-cleanup.timer
```

Проверьте определение и пробный запуск без вывода ключей кеша:

```sh
systemctl cat leave-desk-cache-cleanup.service leave-desk-cache-cleanup.timer
systemctl start leave-desk-cache-cleanup.service
systemctl show -p Result -p ExecMainStatus leave-desk-cache-cleanup.service
```

Ожидаются `Result=success` и `ExecMainStatus=0`. Команда очистки ничего не
выводит при успехе.
