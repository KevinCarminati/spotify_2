import { createRoot } from "react-dom/client";
import { App } from "./App";
import { notify, start } from "./store";
import "./style.css";

createRoot(document.getElementById("root")!).render(<App />);
start().catch((e) => notify(`Não foi possível abrir a biblioteca: ${e}`));
