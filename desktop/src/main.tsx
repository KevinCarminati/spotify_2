import { createRoot } from "react-dom/client";
import { App } from "./App";
import { updatePreset } from "./Equalizer";
import { notify, start } from "./store";
import "./style.css";

createRoot(document.getElementById("root")!).render(<App />);
start().then(updatePreset).catch((e) => notify(`Não foi possível abrir a biblioteca: ${e}`));
