@echo off
title BOVA11 Spreads — Servidor Local
echo.
echo  ============================================
echo   BOVA11 Spreads — Servidor Local (porta 8765)
echo  ============================================
echo.
echo  Mantenha esta janela aberta enquanto usa o app.
echo  Feche-a para encerrar o servidor.
echo.
powershell.exe -ExecutionPolicy Bypass -NoExit -File "%~dp0bova11_server.ps1"
