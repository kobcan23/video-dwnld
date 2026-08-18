$src = Get-Content /home/user/video-dwnld/obd-bt-reader/Read-ObdCodes.ps1 -Raw
$tokens = $null; $errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($src, [ref]$tokens, [ref]$errors)
$fn = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'ConvertTo-DtcCodes' }, $true)
Invoke-Expression $fn[0].Extent.Text

$cases = @(
  @{ N='CAN, 2 кода';             R="430201330420";                    P='43'; E=@('P0133','P0420') }
  @{ N='CAN, ошибок нет';         R="4300";                            P='43'; E=@() }
  @{ N='ISO9141, 1 код + пустые'; R="43013300000000";                  P='43'; E=@('P0133') }
  @{ N='NO DATA (= нет ошибок)';  R="NO DATA";                         P='43'; E=@() }
  @{ N='SEARCHING в начале';      R="SEARCHING...`r430201330420";      P='43'; E=@('P0133','P0420') }
  @{ N='многокадровый, 4 кода';   R="00A`r0:4304013304`r1:2001210107"; P='43'; E=@('P0133','P0420','P0121','P0107') }
  @{ N='режим 07 (pending)';      R="47014001";                        P='47'; E=@('C0001') }
  @{ N='режим 0A (permanent)';    R="4A0101330420";                    P='4A'; E=@('P0133','P0420') }
  @{ N='смесь P/C/B систем';      R="4304013301335010 8AB0";           P='43'; E=@('P0133','P0133','C1010','B0AB0') }
  @{ N='эхо команды перед отв.';  R="03`r430201330420";                P='43'; E=@('P0133','P0420') }
  @{ N='UNABLE TO CONNECT';       R="UNABLE TO CONNECT";               P='43'; E=$null }
  @{ N='CAN ERROR';               R="CAN ERROR";                       P='43'; E=$null }
)

$fail = 0
foreach ($c in $cases) {
  $res = ConvertTo-DtcCodes -Raw $c.R -ResponsePrefix $c.P
  $got = @($res.Codes)
  if ($null -eq $c.E) {
    $ok = ($got.Count -eq 0) -and $res.Note; $exp = '(сообщение о сбое связи)'
  } else {
    $ok = (($got -join ',') -eq (@($c.E) -join ',')); $exp = (@($c.E) -join ',')
  }
  if (-not $ok) { $fail++ }
  "{0}  {1,-26} ждём [{2}]  получили [{3}]" -f $(if($ok){'OK  '}else{'FAIL'}), $c.N, $exp, ($got -join ',')
}
""
if ($fail) { "ПРОВАЛЕНО: $fail"; exit 1 } else { "Все $($cases.Count) тестов разбора пройдены." }
