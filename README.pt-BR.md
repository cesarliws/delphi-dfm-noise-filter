# DFM Noise Filter

[English](README.md) | **Português**

Pacote design-time para Delphi 10.4 Sydney. Ele impede que o ruído que a IDE gera ao abrir um form chegue ao `.dfm` salvo: propriedades `Explicit*`, `ColorSchemeName` trocado, links de `Images`/`ImageIndex` perdidos, defaults novos, propriedades e objetos reordenados, índices `[n]` deslocados e objetos herdados vazios. Só as alterações feitas na sessão chegam ao arquivo.

## Como funciona

1. **Ao abrir o form no designer**, o pacote guarda o `.dfm` do disco (o *original*) e uma foto do form como a IDE o gravaria naquele momento (a *baseline*, já com o ruído da carga). A foto é feita escrevendo o root do designer com um `TWriter`, sem passar pelo `GetFormResource`, que pode abrir diálogos de validação.
2. **Depois que a IDE salva**, ele tira outra foto. O que difere entre as duas foi feito nesta sessão: Object Inspector, mouse, editores de componente (cxGrid, LayoutControl), collections, renomeações e mudanças vindas do ancestral.
3. **O merge** usa a estrutura do arquivo salvo (componentes, nomes, ordem) e, para cada objeto, as propriedades do original. As exceções são as propriedades alteradas na sessão, que vêm do arquivo salvo. Objetos que a IDE removeu sem o usuário excluir voltam. Objetos herdados que a IDE criou só por ruído saem.
4. O `.dfm` é regravado com a **mesma data/hora** que a IDE deu a ele, para a IDE não perguntar se quer recarregar.

## Casos especiais

- **DFM binário**: não é filtrado.
- **Edição como texto (Alt+F12)**: o texto que a IDE mostra já vem com o ruído do designer. Ao fechar o designer, o pacote guarda o estado do form e o texto como foi aberto. Ao salvar o texto, ficam só as linhas que você mudou. Ao voltar para o designer, o que foi mudado como texto conta como alteração sua no próximo salvamento. A codificação do arquivo (win1252 ou UTF-8) continua sendo decidida pela IDE.
- **Arquivo alterado no disco** (pull/checkout com a IDE aberta) e recarregado: o pacote recomeça do zero com o novo arquivo.
- **Designer recriado sem o arquivo ter mudado**: o que difere da baseline é mantido ao salvar, e a baseline não é tirada de novo.
- **Componente renomeado**: a IDE avisa e o merge acompanha.
- **Controles dentro de um `TdxLayoutControl`**: `Left`, `Top`, `Width`, `Height` e `TabOrder` são calculados pelo layout (o tamanho fica no item, em `ControlOptions.OriginalWidth/Height`), então sempre ficam como no arquivo. Trocar de aba no designer não suja o diff. A lista é configurável (`ManagedProps`).
- **Abertura da unit e primeira exibição (F12)**: a IDE carrega o form em memória quando a unit é aberta, mesmo mostrando só o código. Na primeira vez que o form aparece, os controles são criados e os layouts calculados. Nos 5 segundos depois de cada um desses momentos, avisos do designer não contam como edição.
- **Ordem dos objetos e índices `[n]`**: voltam ao original, a não ser que tenham mudado na sessão (Bring to Front/Send to Back, por exemplo). Isso cobre a dxBar, que reorganiza os itens por categoria ao carregar, e os índices dos forms herdados, que se deslocam quando o form base muda.
- **Forms base abertos implicitamente**: para abrir um form herdado, a IDE carrega o form pai como módulo, mesmo sem aba. Se a carga "suja" o pai, um Save All o grava. O filtro acompanha esses módulos também.
- **Links para módulos não carregados** (um data module que não está no projeto ativo, por exemplo): se a IDE perguntar se deve remover os links ao salvar, o filtro mantém os links no arquivo.
- **Limitação conhecida**: se a IDE omitir um objeto herdado no mesmo container em que o usuário reordenou objetos, o objeto é restaurado, mas pode ficar em outra posição do arquivo. Isso não muda nada na carga (a posição de um herdado vem do ancestral ou do `[n]`), só o diff.
- **Erro de qualquer tipo**: o arquivo fica exatamente como a IDE gravou, e o erro aparece no log e no Messages.

## Cláusula uses do .dpr (opcional)

Quando a estrutura do projeto muda (unit adicionada, removida ou renomeada, form renomeado, algumas Project Options), a IDE regenera toda a cláusula `uses` do `.dpr` a partir da sua própria lista de units do projeto. Blocos `{$IFDEF}`/`{$ELSE}`, comentários e units que ela não gerencia podem sumir ou mudar de lugar, e uma unit nova pode cair dentro de um `{$IFDEF}` no final.

Com **Keep the .dpr uses clause** ligado, o pacote guarda o texto de cada `.dpr` aberto e acompanha as suas próprias edições nele. Quando a IDE reescreve a cláusula, ela é refeita a partir do texto anterior, só com a mudança real, direto no editor:

- unit removida do projeto: sai só a linha dela;
- unit adicionada (ou uma unit que a própria IDE inclui, como `Vcl.Themes` para os estilos): entra depois da última entrada fora de diretiva condicional;
- unit renomeada (Save As) ou form renomeado: só aquela entrada muda, no mesmo lugar;
- diretivas, comentários, units sem `in '...'` e duplicatas em `{$IFDEF}`/`{$ELSE}` ficam como estavam.

Uma mudança na cláusula é tratada como da IDE quando houve um aviso do projeto nos últimos 5 segundos, ou quando o `.dpr` não é o arquivo do editor ativo. Se a mudança não puder ser aplicada com segurança, a cláusula fica como a IDE escreveu e o log diz por quê. O bloco `begin..end` (`Application.CreateForm`, título) fica como a IDE escreve. A opção vem desligada e, por enquanto, só foi testada com projetos de exemplo.

## Instalação

1. Abra `DfmNoiseFilter.dpk` no Delphi 10.4, clique com o botão direito no projeto e use **Build** e depois **Install**.
2. O menu fica em **Tools → DFM Noise Filter**:
   - **Enabled**: liga/desliga. Desligado, a IDE salva como sempre; serve como "salvar sem filtro".
   - **Close all forms**: fecha todos os forms. Os que estão iguais à abertura (sem contar o que o layout calcula) e com o `.pas` sem alteração fecham **sem perguntar e sem salvar**; os outros fecham normalmente, com a pergunta. Os herdados fecham antes dos pais.
   - **Keep the .dpr uses clause when the IDE rewrites it** (desligado por padrão): veja a seção acima.
   - **Save forms that only have IDE noise** (desligado por padrão): forms que a IDE marca como modificados só por causa do ruído são salvos em silêncio. O arquivo no disco não muda, e a IDE para de perguntar "salvar alterações?" ao fechar. Só vale para forms abertos há mais de 5 segundos, no máximo 3 vezes seguidas por form. Em forms que herdam do mesmo pai ou compartilham data modules, salvar um marca os outros como modificados de novo, por isso o padrão é desligado; prefira o **Close all forms**.
   - **Log**: `errors only`, `one line per save` (padrão), `detailed` (o que foi descartado, agrupado por container) e `diagnostic` (tudo, linha a linha, mais cópias dos arquivos envolvidos).
   - **Open log file**: abre o `%TEMP%\DfmNoiseFilter\DfmNoiseFilter.log`.
   - **Track forms already open**: passa a acompanhar forms abertos antes de o pacote ser carregado.
   - **Reload settings from the registry**: relê as configurações sem reiniciar a IDE.
3. No menu do botão direito da aba do editor, logo abaixo de **Close Page**, fica o **Close All**. Ele faz o mesmo que o **Close all forms** e depois fecha também os demais arquivos abertos (units sem form, textos), com a pergunta normal da IDE se tiverem alterações. Projetos não são fechados.

## Configurações (`HKCU\Software\DfmNoiseFilter`)

O pacote cria os valores com o padrão na primeira vez que carrega.

| Valor | Tipo | Padrão |
|---|---|---|
| `Enabled` | booleano | ligado |
| `AutoSaveNoise` | booleano | desligado |
| `LogLevel` | inteiro | `1` (0 = só erros, 1 = uma linha por salvamento, 2 = detalhado, 3 = diagnóstico) |
| `ProtectDpr` | booleano | desligado |
| `ManagedProps` | texto | `TdxLayoutControl=Left,Top,Width,Height,TabOrder,ExplicitLeft,ExplicitTop,ExplicitWidth,ExplicitHeight` |

`ManagedProps` lista, por classe de container, as propriedades dos filhos que o próprio container calcula. Elas sempre ficam como no arquivo, a não ser que o componente seja novo. Para incluir outro container, separe com `;`, por exemplo: `TdxLayoutControl=Left,Top,...;TMeuPainel=Left,Top`. Depois de editar, use **Reload settings from the registry**.

## Como conferir

1. Coloque o log em **detailed**.
2. Abra um form que costuma "sujar", não mexa em nada e salve com Ctrl+S.
   - Esperado: no log, `N IDE changes discarded, 0 changes kept`, e `git diff` vazio para o `.dfm`.
3. Mude um Caption, mova um controle e salve.
   - Esperado: o `git diff` mostra **só** essas mudanças.
4. Se algo sair errado, desligue o filtro em **Tools → DFM Noise Filter → Enabled**, coloque o log em **diagnostic**, repita e guarde o log e o diff.

## Arquivos

| Arquivo | O que é |
|---|---|
| `DfmText.pas` | Parser/escritor de DFM em texto (ida e volta byte a byte) |
| `DfmMerge.pas` | Comparação das fotos (`ComputeDfmChanges`) e merge (`MergeDfmText`) |
| `DprUses.pas` | Parser e merge da cláusula uses do `.dpr` (`MergeDprUses`) |
| `DprGuard.pas` | Integração do `.dpr` com a IDE (notifier do projeto, buffer do editor) |
| `DfmNoiseFilterReg.pas` | Integração com a IDE (notifiers, menus, log) |
| `tests/TestIdentity.dpr` | Lê e regrava todos os DFMs de uma pasta e confere se são idênticos |
| `tests/TestMerge.dpr` + `tests/gen_cases.py` | Gera casos com ruído e com edições do usuário a partir de DFMs reais e confere o merge |
| `tests/TestDpr.dpr` + `tests/dpr/` | Casos de `.dpr` (antes, como a IDE reescreveu, esperado) e a conferência deles |

As duas units do núcleo compilam também com Free Pascal (`{$mode delphi}`). Os testes rodaram sobre cerca de 200 DFMs em texto de um projeto em produção:
- identidade: todos iguais byte a byte (27 mil objetos, 170 mil propriedades);
- `.dpr`: 16 casos montados a partir do comportamento relatado da IDE (`{$IFDEF}` no final, duplicatas em `{$IFDEF}`/`{$ELSE}`, comentários, remoção, Save As, form renomeado, estilos, libraries);
- merge: 374 casos sintéticos, com só ruído e com ruído mais edição, exclusão, inclusão, renomeação e reordenação, mais casos reais que voltam iguais ao controle de versão.

## Licença

MIT. Veja [LICENSE](LICENSE).

Copyright (c) 2026 Cesar Romero <cesarliws@gmail.com>
